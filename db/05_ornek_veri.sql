-- Tatbikat senaryosu: kişiler, numaralar ve miktarlar kurgudur.
SET search_path = afet;
SELECT set_config('afet.kullanici', 'kurulum', false);

INSERT INTO bolge (il, ad, nufus) VALUES
 ('Hatay','Tatbikat Bölgesi A',42000),('Hatay','Tatbikat Bölgesi B',18500),('Malatya','Tatbikat Bölgesi C',27300),
 ('Adıyaman','Tatbikat Bölgesi D',15800),('Kahramanmaraş','Tatbikat Bölgesi E',36400);
INSERT INTO kategori (ad) VALUES ('Barınma'),('Gıda'),('Hijyen'),('Isınma'),('Sağlık');
INSERT INTO malzeme (kategori_id, ad, birim, birim_agirlik_kg, kritik_seviye) VALUES
 (1,'Aile çadırı','adet',35,100),(1,'Uyku tulumu','adet',2,500),(2,'Gıda kolisi','koli',12,400),
 (2,'İçme suyu (5 L)','adet',5,1500),(3,'Hijyen paketi','paket',3,300),(3,'Bebek bezi','paket',2.5,250),
 (4,'Battaniye','adet',1.8,800),(4,'Elektrikli ısıtıcı','adet',4,120),(5,'İlk yardım çantası','adet',1.5,150);
INSERT INTO depo (ad, il) VALUES ('Adana Ana Depo','Adana'),('Gaziantep Lojistik Merkezi','Gaziantep'),('Elazığ Bölge Deposu','Elazığ');
INSERT INTO arac (plaka, tip, kapasite_kg) VALUES
 ('01 AFT 001','tir',20000),('01 AFT 002','kamyon',8000),('27 AFT 003','kamyon',8000),('27 AFT 004','kamyonet',1500),('23 AFT 005','kamyonet',1500);
-- T.C. numaraları bilerek geçersizdir (sağlama basamakları tutmaz)
INSERT INTO gonullu (ad, soyad, tc_no, telefon, gorev) VALUES
 ('Deniz','Örnek','10000000001','05000000001','sofor'),('Ekin','Deneme','10000000002','05000000002','sofor'),
 ('Umay','Kurgu','10000000003','05000000003','sofor'),('Toprak','Taslak','10000000004','05000000004','depo'),
 ('Yağmur','Temsili','10000000005','05000000005','saha'),('Bulut','Varsayım','10000000006','05000000006','saha'),
 ('Güneş','Prova','10000000007','05000000007','sofor'),('Çınar','Senaryo','10000000008','05000000008','saha');

-- Demo hesapları (yalnızca yerel sunum için)
INSERT INTO kullanici VALUES
 ('koordinator', crypt('Koordinator2026', gen_salt('bf')), 'koordinator', NULL),
 ('depo',        crypt('Depo2026',        gen_salt('bf')), 'depo', 4),
 ('gonullu',     crypt('Gonullu2026',     gen_salt('bf')), 'gonullu', 5);

SELECT set_config('afet.neden', 'açılış stoğu', false);
INSERT INTO stok VALUES
 (1,1,50),(1,2,400),(1,3,350),(1,4,1200),(1,5,220),(1,7,600),(1,8,45),(1,9,80),
 (2,1,70),(2,2,260),(2,3,180),(2,4,700),(2,6,140),(2,7,350),(2,9,40),
 (3,1,25),(3,3,90),(3,4,300),(3,5,60),(3,7,150),(3,8,30);

DO $$
DECLARE t int; s int;
BEGIN
    CALL sp_talep_olustur(1,5,'Çadır alanı kuruluyor, gece sıcaklığı düşük.','[{"malzeme_id":1,"miktar":80},{"malzeme_id":7,"miktar":400},{"malzeme_id":4,"miktar":600}]',t);
    CALL sp_sevkiyat_olustur(t,2,3,1,now() - interval '2 hours',6,'[{"malzeme_id":1,"miktar":20},{"malzeme_id":7,"miktar":150}]',s);
    CALL sp_talep_olustur(3,4,'Toplanma merkezinde gıda ihtiyacı.','[{"malzeme_id":3,"miktar":150},{"malzeme_id":4,"miktar":400}]',t);
    CALL sp_sevkiyat_olustur(t,1,2,2,now() - interval '9 hours',7,'[{"malzeme_id":3,"miktar":100},{"malzeme_id":4,"miktar":200}]',s);
    CALL sp_sevkiyat_teslim(s);
    CALL sp_talep_olustur(4,3,'Bebekli aileler için.','[{"malzeme_id":6,"miktar":60},{"malzeme_id":5,"miktar":40}]',t);
    CALL sp_talep_olustur(5,5,'Sahra revirinde malzeme azaldı.','[{"malzeme_id":9,"miktar":50},{"malzeme_id":8,"miktar":20}]',t);
    CALL sp_talep_olustur(2,2,'Battaniye takviyesi.','[{"malzeme_id":7,"miktar":100}]',t);
    CALL sp_sevkiyat_olustur(t,3,5,3,now() - interval '5 hours',4,'[{"malzeme_id":7,"miktar":100}]',s);
    CALL sp_sevkiyat_teslim(s);
    CALL sp_talep_olustur(2,3,'Ek hijyen paketi.','[{"malzeme_id":5,"miktar":120}]',t);
END $$;
UPDATE talep SET olusturma = now() - make_interval(hours => 40 - talep_id * 4);
