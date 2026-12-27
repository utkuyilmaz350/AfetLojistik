-- 200.000 geçici hareketle indeks öncesi/sonrası karşılaştırma. Sonda ROLLBACK olduğu için hiçbir şey kalıcı değildir.
BEGIN;
SET LOCAL search_path = afet;
SET LOCAL max_parallel_workers_per_gather = 0;
INSERT INTO stok_hareket (depo_id, malzeme_id, fark, neden, kullanici, zaman)
SELECT s.depo_id, s.malzeme_id, 1, 'performans', 'test', now() - make_interval(secs => i * 10)
FROM generate_series(0, 199999) i
JOIN (SELECT *, row_number() OVER (ORDER BY depo_id, malzeme_id) - 1 AS n, count(*) OVER () AS c FROM stok) s ON s.n = i % s.c;
DROP INDEX ix_hareket_gecmis;
ANALYZE stok_hareket;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM stok_hareket WHERE depo_id = 1 AND malzeme_id = 7 ORDER BY zaman DESC LIMIT 20;
CREATE INDEX ix_hareket_gecmis ON stok_hareket (depo_id, malzeme_id, zaman DESC);
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM stok_hareket WHERE depo_id = 1 AND malzeme_id = 7 ORDER BY zaman DESC LIMIT 20;
ROLLBACK;
