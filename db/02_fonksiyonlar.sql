-- Kullanıcı tanımlı fonksiyonlar, tetikleyici ve stored procedure'ler
SET search_path = afet;

CREATE FUNCTION fn_maskele(p_metin text, p_bas int, p_son int) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT left(p_metin, p_bas) || repeat('*', greatest(length(p_metin) - p_bas - p_son, 0)) || right(p_metin, p_son)
$$;

-- Talebin teslim edilen yüzdesi
CREATE FUNCTION fn_karsilanma_orani(p_talep int) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = afet, pg_temp AS $$
    SELECT coalesce(round(100.0 * (
               SELECT sum(sk.miktar) FROM sevkiyat s JOIN sevkiyat_kalem sk USING (sevkiyat_id)
               WHERE s.talep_id = p_talep AND s.durum = 'teslim')
           / (SELECT sum(miktar) FROM talep_kalem WHERE talep_id = p_talep), 1), 0)
$$;

-- Parola doğruysa rolü döndürür; uygulama parola özetlerini hiç göremez
CREATE FUNCTION fn_giris(p_kullanici text, p_parola text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = afet, pg_temp AS $$
    SELECT rol FROM kullanici
    WHERE kullanici_adi = p_kullanici AND parola_ozeti = crypt(p_parola, parola_ozeti)
$$;

CREATE FUNCTION tg_stok_hareket() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
DECLARE v_fark int := NEW.miktar - CASE WHEN TG_OP = 'UPDATE' THEN OLD.miktar ELSE 0 END;
BEGIN
    IF v_fark <> 0 THEN
        INSERT INTO stok_hareket (depo_id, malzeme_id, fark, neden, kullanici)
        VALUES (NEW.depo_id, NEW.malzeme_id, v_fark,
                coalesce(nullif(current_setting('afet.neden', true), ''), 'elle düzeltme'),
                coalesce(nullif(current_setting('afet.kullanici', true), ''), session_user));
    END IF;
    RETURN NULL;
END $$;
CREATE TRIGGER trg_stok_hareket AFTER INSERT OR UPDATE OF miktar ON stok
    FOR EACH ROW EXECUTE FUNCTION tg_stok_hareket();

-- p_kalemler biçimi: [{"malzeme_id": 1, "miktar": 50}, ...]
CREATE PROCEDURE sp_talep_olustur(p_bolge int, p_aciliyet int, p_aciklama text, p_kalemler jsonb, INOUT p_talep int DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
BEGIN
    IF coalesce(jsonb_array_length(p_kalemler), 0) = 0 THEN
        RAISE EXCEPTION 'Talepte en az bir malzeme olmalı.';
    END IF;
    INSERT INTO talep (bolge_id, aciliyet, aciklama)
    VALUES (p_bolge, p_aciliyet, nullif(trim(p_aciklama), '')) RETURNING talep_id INTO p_talep;
    INSERT INTO talep_kalem (talep_id, malzeme_id, miktar)
    SELECT p_talep, k.malzeme_id, sum(k.miktar)
    FROM jsonb_to_recordset(p_kalemler) AS k(malzeme_id int, miktar int) GROUP BY k.malzeme_id;
END $$;

CREATE PROCEDURE sp_talep_iptal(p_talep int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
BEGIN
    PERFORM 1 FROM talep WHERE talep_id = p_talep AND durum = 'acik' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Yalnızca açık talepler iptal edilebilir.'; END IF;
    IF EXISTS (SELECT 1 FROM sevkiyat WHERE talep_id = p_talep AND durum = 'aktif') THEN
        RAISE EXCEPTION 'Bu talebin aktif sevkiyatı var; önce sevkiyatı sonuçlandırın.';
    END IF;
    UPDATE talep SET durum = 'iptal' WHERE talep_id = p_talep;
END $$;

CREATE PROCEDURE sp_stok_giris(p_depo int, p_malzeme int, p_miktar int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
BEGIN
    IF p_miktar IS NULL OR p_miktar <= 0 THEN RAISE EXCEPTION 'Giriş miktarı sıfırdan büyük olmalı.'; END IF;
    PERFORM set_config('afet.neden', 'stok girişi', true);
    INSERT INTO stok VALUES (p_depo, p_malzeme, p_miktar)
    ON CONFLICT (depo_id, malzeme_id) DO UPDATE SET miktar = stok.miktar + EXCLUDED.miktar;
END $$;

-- Sevkiyat açma ve stoktan düşme tek işlemdir: bir kural bozulursa hiçbir değişiklik kalmaz.
CREATE PROCEDURE sp_sevkiyat_olustur(p_talep int, p_depo int, p_arac int, p_sofor int,
    p_cikis timestamptz, p_sure_saat int, p_kalemler jsonb, INOUT p_sevkiyat int DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
DECLARE k record; v_kalan int; v_stok int; v_agirlik numeric := 0; v_kapasite int;
BEGIN
    IF coalesce(jsonb_array_length(p_kalemler), 0) = 0 THEN
        RAISE EXCEPTION 'Sevkiyatta en az bir malzeme olmalı.';
    END IF;
    IF p_sure_saat IS NULL OR p_sure_saat <= 0 THEN RAISE EXCEPTION 'Yolculuk süresi sıfırdan büyük olmalı.'; END IF;

    -- Talep satırını kilitle: aynı talebe eş zamanlı iki sevkiyat fazla malzeme gönderemesin
    PERFORM 1 FROM talep WHERE talep_id = p_talep AND durum = 'acik' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Talep açık değil.'; END IF;
    IF NOT EXISTS (SELECT 1 FROM gonullu WHERE gonullu_id = p_sofor AND gorev = 'sofor') THEN
        RAISE EXCEPTION 'Seçilen kişi şoför değil.';
    END IF;
    IF EXISTS (SELECT 1 FROM sevkiyat WHERE durum = 'aktif' AND upper(donem) <= now()
               AND (arac_id = p_arac OR sofor_id = p_sofor)) THEN
        RAISE EXCEPTION 'Araç veya şoför, gecikmiş ve henüz teslim edilmemiş bir sevkiyatta.';
    END IF;

    INSERT INTO sevkiyat (talep_id, depo_id, arac_id, sofor_id, donem)
    VALUES (p_talep, p_depo, p_arac, p_sofor, tstzrange(p_cikis, p_cikis + make_interval(hours => p_sure_saat)))
    RETURNING sevkiyat_id INTO p_sevkiyat;
    PERFORM set_config('afet.neden', 'sevkiyat ' || p_sevkiyat, true);

    -- Malzeme sırasıyla kilitlemek deadlock'u önler
    FOR k IN SELECT x.malzeme_id, sum(x.miktar)::int AS miktar, m.ad, m.birim_agirlik_kg
             FROM jsonb_to_recordset(p_kalemler) AS x(malzeme_id int, miktar int)
             JOIN malzeme m USING (malzeme_id)
             GROUP BY x.malzeme_id, m.ad, m.birim_agirlik_kg ORDER BY x.malzeme_id
    LOOP
        SELECT tk.miktar - coalesce((SELECT sum(sk.miktar) FROM sevkiyat s JOIN sevkiyat_kalem sk USING (sevkiyat_id)
                 WHERE s.talep_id = p_talep AND s.durum <> 'iptal' AND sk.malzeme_id = k.malzeme_id), 0)
        INTO v_kalan FROM talep_kalem tk WHERE tk.talep_id = p_talep AND tk.malzeme_id = k.malzeme_id;
        IF v_kalan IS NULL THEN RAISE EXCEPTION '% bu talepte yok.', k.ad; END IF;
        IF k.miktar > v_kalan THEN
            RAISE EXCEPTION '% için kalan ihtiyaç %, gönderilmek istenen %.', k.ad, v_kalan, k.miktar;
        END IF;

        SELECT miktar INTO v_stok FROM stok WHERE depo_id = p_depo AND malzeme_id = k.malzeme_id FOR UPDATE;
        IF coalesce(v_stok, 0) < k.miktar THEN
            RAISE EXCEPTION 'Yetersiz stok: % için depoda % var, % istendi.', k.ad, coalesce(v_stok, 0), k.miktar;
        END IF;

        INSERT INTO sevkiyat_kalem VALUES (p_sevkiyat, k.malzeme_id, k.miktar);
        UPDATE stok SET miktar = miktar - k.miktar WHERE depo_id = p_depo AND malzeme_id = k.malzeme_id;
        v_agirlik := v_agirlik + k.miktar * k.birim_agirlik_kg;
    END LOOP;

    SELECT kapasite_kg INTO v_kapasite FROM arac WHERE arac_id = p_arac;
    IF v_agirlik > v_kapasite THEN
        RAISE EXCEPTION 'Araç kapasitesi aşıldı: yük % kg, kapasite % kg.', round(v_agirlik), v_kapasite;
    END IF;
END $$;

CREATE PROCEDURE sp_sevkiyat_teslim(p_sevkiyat int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
DECLARE v_talep int; v_cikis timestamptz;
BEGIN
    SELECT talep_id, lower(donem) INTO v_talep, v_cikis
    FROM sevkiyat WHERE sevkiyat_id = p_sevkiyat AND durum = 'aktif' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sevkiyat aktif değil.'; END IF;
    IF v_cikis > now() THEN RAISE EXCEPTION 'Henüz yola çıkmamış sevkiyat teslim edilemez.'; END IF;
    PERFORM 1 FROM talep WHERE talep_id = v_talep FOR UPDATE;
    UPDATE sevkiyat SET durum = 'teslim', teslim_zamani = now() WHERE sevkiyat_id = p_sevkiyat;
    -- Tüm kalemler teslim edildiyse talebi kapat
    IF NOT EXISTS (
        SELECT 1 FROM talep_kalem tk WHERE tk.talep_id = v_talep AND tk.miktar > coalesce((
            SELECT sum(sk.miktar) FROM sevkiyat s JOIN sevkiyat_kalem sk USING (sevkiyat_id)
            WHERE s.talep_id = v_talep AND s.durum = 'teslim' AND sk.malzeme_id = tk.malzeme_id), 0)
    ) THEN
        UPDATE talep SET durum = 'tamamlandi' WHERE talep_id = v_talep;
    END IF;
END $$;

-- İptalde malzeme çıktığı depoya geri yazılır
CREATE PROCEDURE sp_sevkiyat_iptal(p_sevkiyat int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = afet, pg_temp AS $$
DECLARE v_depo int; k record;
BEGIN
    UPDATE sevkiyat SET durum = 'iptal' WHERE sevkiyat_id = p_sevkiyat AND durum = 'aktif' RETURNING depo_id INTO v_depo;
    IF NOT FOUND THEN RAISE EXCEPTION 'Yalnızca aktif sevkiyat iptal edilebilir.'; END IF;
    PERFORM set_config('afet.neden', 'sevkiyat iptali ' || p_sevkiyat, true);
    FOR k IN SELECT malzeme_id, miktar FROM sevkiyat_kalem WHERE sevkiyat_id = p_sevkiyat ORDER BY malzeme_id LOOP
        UPDATE stok SET miktar = miktar + k.miktar WHERE depo_id = v_depo AND malzeme_id = k.malzeme_id;
    END LOOP;
END $$;
