SET search_path = afet;

-- Her talep kaleminin istenen / yolda / teslim / kalan miktarı
CREATE VIEW v_talep_kalem_durum AS
SELECT tk.talep_id, tk.malzeme_id, m.ad AS malzeme, m.birim, tk.miktar AS istenen,
       coalesce(g.yolda, 0)::int AS yolda, coalesce(g.teslim, 0)::int AS teslim,
       (tk.miktar - coalesce(g.yolda, 0) - coalesce(g.teslim, 0))::int AS kalan
FROM talep_kalem tk
JOIN malzeme m USING (malzeme_id)
LEFT JOIN (
    SELECT s.talep_id, sk.malzeme_id,
           sum(sk.miktar) FILTER (WHERE s.durum = 'aktif')  AS yolda,
           sum(sk.miktar) FILTER (WHERE s.durum = 'teslim') AS teslim
    FROM sevkiyat s JOIN sevkiyat_kalem sk USING (sevkiyat_id) GROUP BY 1, 2
) g ON g.talep_id = tk.talep_id AND g.malzeme_id = tk.malzeme_id;

CREATE VIEW v_talep_ozet AS
SELECT t.talep_id, b.il, b.ad AS bolge, t.aciliyet, t.aciklama, t.durum, t.olusturma,
       fn_karsilanma_orani(t.talep_id) AS oran
FROM talep t JOIN bolge b USING (bolge_id);

-- Gönderilecek malzemesi kalan açık talepler
CREATE VIEW v_bekleyen_talepler AS
SELECT o.* FROM v_talep_ozet o
WHERE o.durum = 'acik'
  AND EXISTS (SELECT 1 FROM v_talep_kalem_durum k WHERE k.talep_id = o.talep_id AND k.kalan > 0);

CREATE VIEW v_kritik_stok AS
SELECT m.malzeme_id, m.ad AS malzeme, m.birim, coalesce(sum(s.miktar), 0)::int AS toplam, m.kritik_seviye
FROM malzeme m LEFT JOIN stok s USING (malzeme_id)
GROUP BY m.malzeme_id HAVING coalesce(sum(s.miktar), 0) < m.kritik_seviye;

CREATE VIEW v_bolge_karsilanma AS
SELECT b.bolge_id, b.il, b.ad AS bolge, sum(k.istenen)::int AS istenen, sum(k.teslim)::int AS teslim,
       round(100.0 * sum(k.teslim) / sum(k.istenen), 1) AS oran
FROM bolge b JOIN talep t USING (bolge_id) JOIN v_talep_kalem_durum k USING (talep_id)
WHERE t.durum <> 'iptal' GROUP BY b.bolge_id;

CREATE VIEW v_sevkiyat_ozet AS
SELECT s.sevkiyat_id, s.talep_id, d.ad AS depo, b.il, b.ad AS bolge, a.plaka, g.ad || ' ' || g.soyad AS sofor,
       lower(s.donem) AS cikis, upper(s.donem) AS tahmini_varis, s.teslim_zamani,
       CASE WHEN s.durum <> 'aktif' THEN s.durum
            WHEN lower(s.donem) > now() THEN 'planlandi'
            WHEN upper(s.donem) <= now() THEN 'gecikti' ELSE 'yolda' END AS durum,
       y.icerik, y.agirlik_kg
FROM sevkiyat s JOIN depo d USING (depo_id) JOIN arac a USING (arac_id) JOIN gonullu g ON g.gonullu_id = s.sofor_id
JOIN talep t USING (talep_id) JOIN bolge b USING (bolge_id)
JOIN LATERAL (SELECT string_agg(sk.miktar || ' ' || m.ad, ', ' ORDER BY m.ad) AS icerik,
                     round(sum(sk.miktar * m.birim_agirlik_kg)) AS agirlik_kg
              FROM sevkiyat_kalem sk JOIN malzeme m USING (malzeme_id)
              WHERE sk.sevkiyat_id = s.sevkiyat_id) y ON true;

CREATE VIEW v_depo_stok AS
SELECT s.depo_id, d.ad AS depo, s.malzeme_id, m.ad AS malzeme, k.ad AS kategori, m.birim, s.miktar
FROM stok s JOIN depo d USING (depo_id) JOIN malzeme m USING (malzeme_id) JOIN kategori k USING (kategori_id);

-- Kişisel veriler maskeli: koordinatör dışındaki roller yalnızca bunu görebilir
CREATE VIEW v_gonullu_maskeli AS
SELECT gonullu_id, ad, soyad, fn_maskele(tc_no, 2, 2) AS tc_no, fn_maskele(telefon, 4, 2) AS telefon, gorev
FROM gonullu;
