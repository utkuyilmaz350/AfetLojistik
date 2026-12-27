-- Roller kur.py tarafından oluşturulur. afet_app oturum açar, her istekte
-- SET LOCAL ROLE ile kullanıcının rolüne geçer. Kendi başına hiçbir tabloyu okuyamaz.
SET search_path = afet;

REVOKE EXECUTE ON FUNCTION fn_maskele(text,int,int), fn_karsilanma_orani(int), fn_giris(text,text), tg_stok_hareket() FROM PUBLIC;
REVOKE EXECUTE ON PROCEDURE sp_talep_olustur(int,int,text,jsonb,int), sp_talep_iptal(int), sp_stok_giris(int,int,int),
    sp_sevkiyat_olustur(int,int,int,int,timestamptz,int,jsonb,int), sp_sevkiyat_teslim(int), sp_sevkiyat_iptal(int) FROM PUBLIC;

GRANT USAGE ON SCHEMA afet TO afet_app, afet_koordinator, afet_depo, afet_gonullu;
GRANT EXECUTE ON FUNCTION fn_giris(text,text) TO afet_app;

-- Herkes: genel durum
GRANT SELECT ON bolge, kategori, malzeme, v_talep_kalem_durum, v_talep_ozet, v_bekleyen_talepler,
    v_bolge_karsilanma, v_kritik_stok TO afet_koordinator, afet_depo, afet_gonullu;
GRANT EXECUTE ON FUNCTION fn_karsilanma_orani(int), fn_maskele(text,int,int) TO afet_koordinator, afet_depo, afet_gonullu;

-- Sahadaki gönüllü ve koordinatör talep açar
GRANT EXECUTE ON PROCEDURE sp_talep_olustur(int,int,text,jsonb,int) TO afet_koordinator, afet_gonullu;

-- Depo sorumlusu ve koordinatör stok ile sevkiyatı yönetir
GRANT SELECT ON depo, arac, stok, stok_hareket, v_depo_stok, v_sevkiyat_ozet, v_gonullu_maskeli TO afet_koordinator, afet_depo;
GRANT EXECUTE ON PROCEDURE sp_stok_giris(int,int,int), sp_sevkiyat_olustur(int,int,int,int,timestamptz,int,jsonb,int),
    sp_sevkiyat_teslim(int) TO afet_koordinator, afet_depo;

-- Yalnızca koordinatör: açık kişisel veri, gönüllü yönetimi, iptaller
GRANT SELECT, INSERT, UPDATE, DELETE ON gonullu TO afet_koordinator;
GRANT EXECUTE ON PROCEDURE sp_talep_iptal(int), sp_sevkiyat_iptal(int) TO afet_koordinator;
