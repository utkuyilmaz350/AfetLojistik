-- AfetLojistik: tablolar, anahtarlar ve kısıtlar (3NF)
CREATE SCHEMA afet;
SET search_path = afet;
CREATE EXTENSION btree_gist SCHEMA afet;   -- EXCLUDE kısıtında "=" ile "&&" birlikte kullanmak için
CREATE EXTENSION pgcrypto   SCHEMA afet;   -- parola özetleri için

CREATE TABLE bolge (
    bolge_id  int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    il        text NOT NULL,
    ad        text NOT NULL,
    nufus     int  NOT NULL CHECK (nufus > 0),
    CONSTRAINT uq_bolge UNIQUE (il, ad)
);

CREATE TABLE kategori (
    kategori_id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ad          text NOT NULL CONSTRAINT uq_kategori_ad UNIQUE
);

CREATE TABLE malzeme (
    malzeme_id       int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    kategori_id      int  NOT NULL REFERENCES kategori ON DELETE RESTRICT,
    ad               text NOT NULL CONSTRAINT uq_malzeme_ad UNIQUE,
    birim            text NOT NULL DEFAULT 'adet',
    birim_agirlik_kg numeric(8,2) NOT NULL CONSTRAINT ck_malzeme_agirlik CHECK (birim_agirlik_kg > 0),
    kritik_seviye    int  NOT NULL DEFAULT 0 CONSTRAINT ck_malzeme_kritik CHECK (kritik_seviye >= 0)
);

CREATE TABLE depo (
    depo_id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ad      text NOT NULL CONSTRAINT uq_depo_ad UNIQUE,
    il      text NOT NULL
);

CREATE TABLE stok (
    depo_id    int NOT NULL REFERENCES depo    ON DELETE RESTRICT,
    malzeme_id int NOT NULL REFERENCES malzeme ON DELETE RESTRICT,
    miktar     int NOT NULL CONSTRAINT ck_stok_negatif_olamaz CHECK (miktar >= 0),
    PRIMARY KEY (depo_id, malzeme_id)
);

CREATE TABLE gonullu (
    gonullu_id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ad         text NOT NULL,
    soyad      text NOT NULL,
    tc_no      text NOT NULL CONSTRAINT uq_gonullu_tc UNIQUE
                    CONSTRAINT ck_gonullu_tc CHECK (tc_no ~ '^[1-9][0-9]{10}$'),
    telefon    text NOT NULL CONSTRAINT ck_gonullu_telefon CHECK (telefon ~ '^05[0-9]{9}$'),
    gorev      text NOT NULL CONSTRAINT ck_gonullu_gorev CHECK (gorev IN ('sofor','depo','saha'))
);

CREATE TABLE arac (
    arac_id      int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    plaka        text NOT NULL CONSTRAINT uq_arac_plaka UNIQUE,
    tip          text NOT NULL CONSTRAINT ck_arac_tip CHECK (tip IN ('kamyonet','kamyon','tir')),
    kapasite_kg  int  NOT NULL CONSTRAINT ck_arac_kapasite CHECK (kapasite_kg > 0)
);

CREATE TABLE talep (
    talep_id   int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    bolge_id   int  NOT NULL REFERENCES bolge ON DELETE RESTRICT,
    aciliyet   int  NOT NULL CONSTRAINT ck_talep_aciliyet CHECK (aciliyet BETWEEN 1 AND 5),
    aciklama   text,
    durum      text NOT NULL DEFAULT 'acik' CONSTRAINT ck_talep_durum CHECK (durum IN ('acik','tamamlandi','iptal')),
    olusturma  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE talep_kalem (
    talep_id   int NOT NULL REFERENCES talep   ON DELETE CASCADE,
    malzeme_id int NOT NULL REFERENCES malzeme ON DELETE RESTRICT,
    miktar     int NOT NULL CONSTRAINT ck_talep_miktar CHECK (miktar > 0),
    PRIMARY KEY (talep_id, malzeme_id)
);

CREATE TABLE sevkiyat (
    sevkiyat_id   int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    talep_id      int NOT NULL REFERENCES talep   ON DELETE RESTRICT,
    depo_id       int NOT NULL REFERENCES depo    ON DELETE RESTRICT,
    arac_id       int NOT NULL REFERENCES arac    ON DELETE RESTRICT,
    sofor_id      int NOT NULL REFERENCES gonullu ON DELETE RESTRICT,
    donem         tstzrange NOT NULL
                  CONSTRAINT ck_sevkiyat_donem CHECK (NOT isempty(donem) AND NOT lower_inf(donem) AND NOT upper_inf(donem)),
    durum         text NOT NULL DEFAULT 'aktif' CONSTRAINT ck_sevkiyat_durum CHECK (durum IN ('aktif','teslim','iptal')),
    teslim_zamani timestamptz,
    CONSTRAINT ck_sevkiyat_teslim CHECK ((durum = 'teslim') = (teslim_zamani IS NOT NULL)),
    -- Aynı araç veya şoför, çakışan zamanlarda iki aktif sevkiyatta olamaz
    CONSTRAINT ex_arac_cakisma  EXCLUDE USING gist (arac_id  WITH =, donem WITH &&) WHERE (durum = 'aktif'),
    CONSTRAINT ex_sofor_cakisma EXCLUDE USING gist (sofor_id WITH =, donem WITH &&) WHERE (durum = 'aktif')
);

CREATE TABLE sevkiyat_kalem (
    sevkiyat_id int NOT NULL REFERENCES sevkiyat ON DELETE CASCADE,
    malzeme_id  int NOT NULL REFERENCES malzeme  ON DELETE RESTRICT,
    miktar      int NOT NULL CONSTRAINT ck_sevkiyat_miktar CHECK (miktar > 0),
    PRIMARY KEY (sevkiyat_id, malzeme_id)
);

-- Stoktaki her değişikliği tetikleyici buraya yazar
CREATE TABLE stok_hareket (
    hareket_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    depo_id    int  NOT NULL,
    malzeme_id int  NOT NULL,
    fark       int  NOT NULL CONSTRAINT ck_hareket_fark CHECK (fark <> 0),
    neden      text NOT NULL,
    kullanici  text NOT NULL,
    zaman      timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (depo_id, malzeme_id) REFERENCES stok ON DELETE RESTRICT
);

CREATE TABLE kullanici (
    kullanici_adi text PRIMARY KEY,
    parola_ozeti  text NOT NULL,
    rol           text NOT NULL CONSTRAINT ck_kullanici_rol CHECK (rol IN ('koordinator','depo','gonullu')),
    gonullu_id    int UNIQUE REFERENCES gonullu ON DELETE SET NULL
);

-- Sorgu performansı: birincil anahtarların karşılamadığı erişim yolları
CREATE INDEX ix_talep_acik          ON talep (aciliyet DESC, olusturma) WHERE durum = 'acik';
CREATE INDEX ix_talep_bolge         ON talep (bolge_id);
CREATE INDEX ix_talep_kalem_malzeme ON talep_kalem (malzeme_id);
CREATE INDEX ix_stok_malzeme        ON stok (malzeme_id) INCLUDE (miktar);
CREATE INDEX ix_sevkiyat_talep      ON sevkiyat (talep_id);
CREATE INDEX ix_sevkiyat_kalem_malz ON sevkiyat_kalem (malzeme_id);
CREATE INDEX ix_hareket_gecmis      ON stok_hareket (depo_id, malzeme_id, zaman DESC);
