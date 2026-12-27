# AfetLojistik

Afet bölgelerinden gelen malzeme taleplerini, depo stoklarını ve sevkiyatları yöneten PostgreSQL projesi. Kurallar ve yetkiler veritabanında uygulanır; Flask arayüzü bunları çağırır.

Örnek veriler kurgusal bir tatbikat senaryosudur.

## Kurulum

Gerekenler: PostgreSQL 16 veya 17, Python 3.11+.

```powershell
python -m venv .venv
```
```powershell
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
```
```powershell
.\.venv\Scripts\python.exe kur.py
```
```powershell
.\.venv\Scripts\python.exe app.py
```

`kur.py`, `postgres` kullanıcısının parolasını sorar, `afetlojistik` veritabanını kurar ve uygulama ayarlarını `.env` dosyasına yazar. Parolanız kaydedilmez. Ardından http://localhost:5000 adresini açın.

Demo hesapları (`koordinator`, `depo`, `gonullu`) ve parolaları `db/05_ornek_veri.sql` içindedir; yalnızca yerel sunum içindir.

Verileri silip baştan kurmak için: `kur.py --sifirla`

## Varlık ilişki modeli

```mermaid
erDiagram
    bolge ||--o{ talep : acar
    talep ||--|{ talep_kalem : icerir
    malzeme ||--o{ talep_kalem : istenir
    kategori ||--o{ malzeme : gruplar
    depo ||--o{ stok : tutar
    malzeme ||--o{ stok : bulunur
    stok ||--o{ stok_hareket : izlenir
    talep ||--o{ sevkiyat : karsilanir
    depo ||--o{ sevkiyat : gonderir
    arac ||--o{ sevkiyat : tasir
    gonullu ||--o{ sevkiyat : surer
    sevkiyat ||--|{ sevkiyat_kalem : icerir
    malzeme ||--o{ sevkiyat_kalem : tasinir
    gonullu |o--o| kullanici : kullanir

    bolge { int bolge_id PK
        text il
        text ad
        int nufus }
    kategori { int kategori_id PK
        text ad UK }
    malzeme { int malzeme_id PK
        int kategori_id FK
        text ad UK
        text birim
        numeric birim_agirlik_kg
        int kritik_seviye }
    depo { int depo_id PK
        text ad UK
        text il }
    stok { int depo_id PK, FK
        int malzeme_id PK, FK
        int miktar }
    stok_hareket { bigint hareket_id PK
        int depo_id FK
        int malzeme_id FK
        int fark
        text neden
        text kullanici
        timestamptz zaman }
    gonullu { int gonullu_id PK
        text ad
        text soyad
        text tc_no UK
        text telefon
        text gorev }
    arac { int arac_id PK
        text plaka UK
        text tip
        int kapasite_kg }
    talep { int talep_id PK
        int bolge_id FK
        int aciliyet
        text aciklama
        text durum
        timestamptz olusturma }
    talep_kalem { int talep_id PK, FK
        int malzeme_id PK, FK
        int miktar }
    sevkiyat { int sevkiyat_id PK
        int talep_id FK
        int depo_id FK
        int arac_id FK
        int sofor_id FK
        tstzrange donem
        text durum
        timestamptz teslim_zamani }
    sevkiyat_kalem { int sevkiyat_id PK, FK
        int malzeme_id PK, FK
        int miktar }
    kullanici { text kullanici_adi PK
        text parola_ozeti
        text rol
        int gonullu_id FK }
```

**Normalizasyon:** Tablolar 3NF'dir. Talep ve sevkiyat içerikleri ayrı kalem tablolarındadır; malzeme adı ve ağırlığı yalnızca `malzeme` tablosunda durur. Yolda, teslim ve kalan miktarlar saklanmaz, view ile hesaplanır.

## İsterlerin karşılığı

| İster | Karşılığı | Dosya |
|---|---|---|
| En az 6 varlık | 13 tablo | `db/01_tablolar.sql` |
| Normalizasyon | 3NF, yukarıdaki model | `db/01_tablolar.sql` |
| Anahtar ve bütünlük stratejisi | Yapay ve bileşik anahtarlar; `RESTRICT`, `CASCADE`, `SET NULL` silme kuralları | `db/01_tablolar.sql` |
| En az 3 türde 5 kısıt | PRIMARY KEY, FOREIGN KEY, UNIQUE, CHECK, NOT NULL, EXCLUDE | `db/01_tablolar.sql` |
| Sorgu performansı | Bileşik, kısmi (`ix_talep_acik`) ve kapsayan (`ix_stok_malzeme`) indeksler; ölçüm | `db/01_tablolar.sql`, `db/06_performans.sql` |
| En az 2 stored procedure | 6 prosedür: talep oluşturma/iptal, stok girişi, sevkiyat oluşturma/teslim/iptal | `db/02_fonksiyonlar.sql` |
| En az 5 view | 8 view | `db/03_viewlar.sql` |
| En az 2 kullanıcı tanımlı fonksiyon | `fn_maskele`, `fn_karsilanma_orani`, `fn_giris` ve stok tetikleyicisi | `db/02_fonksiyonlar.sql` |
| Yetkilendirme ve maskeleme | 3 veritabanı rolü, `v_gonullu_maskeli`, bcrypt parola özeti | `db/04_yetkiler.sql` |
| Ön yüz | Role göre değişen web arayüzü | `app.py`, `templates/` |

## Yetkiler

| İşlem | Koordinatör | Depo sorumlusu | Gönüllü |
|---|---|---|---|
| Talepleri ve genel durumu görme | Evet | Evet | Evet |
| Talep açma | Evet | Hayır | Evet |
| Stok girişi, sevkiyat oluşturma, teslim | Evet | Evet | Hayır |
| Talep veya sevkiyat iptali | Evet | Hayır | Hayır |
| Gönüllülerin T.C. ve telefon bilgisi | Açık | Maskeli | Görmez |

Uygulama veritabanına `afet_app` ile bağlanır ve her istekte `SET LOCAL ROLE` ile kullanıcının rolüne geçer. Arayüzdeki bir kontrol atlansa bile veritabanı yetkisiz işlemi reddeder.

## Performans ölçümü

`db/06_performans.sql`, 200.000 geçici satırla aynı sorguyu indekssiz ve indeksli çalıştırır, sonunda her şeyi geri alır.

| | Plan | Süre |
|---|---|---|
| İndekssiz | Seq Scan + Sort | 21,04 ms |
| `ix_hareket_gecmis` ile | Index Scan | 0,08 ms |

Süreler bir geliştirme bilgisayarında tek çalıştırmanın sonucudur; bilgisayara göre değişir.

```powershell
& "C:\Program Files\PostgreSQL\17\bin\psql.exe" -U postgres -d afetlojistik -f db/06_performans.sql
```

## Sunum akışı

1. `koordinator` ile girin, Durum sayfasında en acil talebi açın.
2. Adana deposundan 60 çadır göndermeyi deneyin. Depoda 50 çadır olduğu için veritabanı reddeder ve stok değişmez.
3. Aynı formu 10 çadırla gönderin (`01 AFT 002`, şoför Güneş Prova). Stok sayfasındaki hareket kaydını gösterin.
4. Aynı araçla ikinci bir sevkiyat deneyin; `EXCLUDE` kısıtı çakışmayı engeller.
5. `depo` ile girip Gönüllüler sayfasında maskelenmiş numaraları gösterin.

## Testler

Testler kurulu veritabanını kullanır ve veriyi değiştirir. Bitince `kur.py --sifirla` çalıştırın.

```powershell
.\.venv\Scripts\python.exe -m unittest -v
```
