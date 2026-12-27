"""Kurulu veritabanına karşı çalışır ve örnek veriyi değiştirir.
Temiz veri için önce ve sonra: python kur.py --sifirla      Çalıştırma: python -m unittest -v"""
import re
import sys
import threading
import unittest
from datetime import datetime, timedelta
from pathlib import Path

import psycopg

KOK = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(KOK))
from app import app, baglan  # noqa: E402

PAROLALAR = dict(re.findall(r"\('(\w+)',\s*crypt\('(\w+)'", (KOK / "db/05_ornek_veri.sql").read_text(encoding="utf-8")))


class Istemci:
    def __init__(self, rol):
        self.c = app.test_client()
        self.c.get("/giris")
        self.post("/giris", kullanici=rol, parola=PAROLALAR[rol])

    def post(self, yol, **veri):
        with self.c.session_transaction() as s:
            veri["csrf"] = s["csrf"] if "csrf" in s else ""
        y = self.c.post(yol, data=veri, follow_redirects=True)
        return y.status_code, y.get_data(as_text=True)

    def get(self, yol):
        y = self.c.get(yol, follow_redirects=True)
        return y.status_code, y.get_data(as_text=True)


def rolde(rol, komut, deger=()):
    with baglan() as c:
        c.execute(f"SET LOCAL ROLE afet_{rol}")
        cur = c.execute(komut, deger)
        return cur.fetchall() if cur.description else None


def stok(depo, malzeme):
    return rolde("koordinator", "SELECT miktar FROM stok WHERE depo_id=%s AND malzeme_id=%s", [depo, malzeme])[0]["miktar"]


def yeni_talep(malzeme, miktar):
    return rolde("koordinator", "CALL sp_talep_olustur(1, 3, 'test', %s::jsonb, NULL)",
                 [f'[{{"malzeme_id":{malzeme},"miktar":{miktar}}}]'])[0]["p_talep"]


def sevk(talep, depo, arac, sofor, malzeme, miktar, gun=0):
    return rolde("depo", "CALL sp_sevkiyat_olustur(%s,%s,%s,%s,now()+make_interval(days=>%s),2,%s::jsonb,NULL)",
                 [talep, depo, arac, sofor, gun, f'[{{"malzeme_id":{malzeme},"miktar":{miktar}}}]'])[0]["p_sevkiyat"]


class Veritabani(unittest.TestCase):
    def test_yetersiz_stok_reddedilir_ve_iz_kalmaz(self):
        t, once = yeni_talep(1, 500), stok(1, 1)
        with self.assertRaisesRegex(psycopg.Error, "Yetersiz stok"):
            sevk(t, 1, 1, 7, 1, once + 1, gun=10)
        self.assertEqual(stok(1, 1), once)
        self.assertEqual(rolde("depo", "SELECT * FROM v_sevkiyat_ozet WHERE talep_id=%s", [t]), [])

    def test_ihtiyactan_fazla_gonderilemez(self):
        with self.assertRaisesRegex(psycopg.Error, "kalan ihtiyaç 10"):
            sevk(yeni_talep(2, 10), 1, 1, 7, 2, 11, gun=11)

    def test_kapasite(self):
        with self.assertRaisesRegex(psycopg.Error, "kapasitesi"):
            sevk(yeni_talep(3, 200), 1, 4, 7, 3, 200, gun=12)

    def test_arac_ve_sofor_cakismasi(self):
        t = yeni_talep(2, 30)
        sevk(t, 1, 1, 7, 2, 5, gun=20)
        with self.assertRaisesRegex(psycopg.errors.ExclusionViolation, "ex_arac"):
            sevk(t, 1, 1, 1, 2, 5, gun=20)
        with self.assertRaisesRegex(psycopg.errors.ExclusionViolation, "ex_sofor"):
            sevk(t, 1, 4, 7, 2, 5, gun=20)

    def test_iptal_stogu_geri_yazar_ve_hareket_tutulur(self):
        once = stok(1, 2)
        s = sevk(yeni_talep(2, 7), 1, 1, 7, 2, 7, gun=30)
        self.assertEqual(stok(1, 2), once - 7)
        rolde("koordinator", "CALL sp_sevkiyat_iptal(%s)", [s])
        self.assertEqual(stok(1, 2), once)
        h = rolde("depo", "SELECT fark FROM stok_hareket WHERE neden IN (%s,%s) ORDER BY hareket_id",
                  [f"sevkiyat {s}", f"sevkiyat iptali {s}"])
        self.assertEqual([x["fark"] for x in h], [-7, 7])

    def test_teslim_talebi_kapatir(self):
        t = yeni_talep(9, 4)
        s = sevk(t, 1, 1, 7, 9, 4)
        rolde("depo", "CALL sp_sevkiyat_teslim(%s)", [s])
        o = rolde("depo", "SELECT durum, oran FROM v_talep_ozet WHERE talep_id=%s", [t])[0]
        self.assertEqual((o["durum"], int(o["oran"])), ("tamamlandi", 100))

    def test_es_zamanli_iki_sevkiyat_stogu_asamaz(self):
        n = stok(3, 8)
        talepler, sonuc = [yeni_talep(8, n), yeni_talep(8, n)], []

        def dene(i):
            try:
                sevk(talepler[i], 3, [1, 2][i], [7, 1][i], 8, n, gun=40)
                sonuc.append("oldu")
            except psycopg.Error as e:
                sonuc.append("red" if "Yetersiz stok" in str(e) else str(e))
        isler = [threading.Thread(target=dene, args=(i,)) for i in (0, 1)]
        [x.start() for x in isler]
        [x.join() for x in isler]
        self.assertEqual(sorted(sonuc), ["oldu", "red"])
        self.assertEqual(stok(3, 8), 0)

    def test_yetkiler(self):
        yasak = [("depo", "SELECT tc_no FROM gonullu"), ("gonullu", "SELECT * FROM v_gonullu_maskeli"),
                 ("koordinator", "SELECT * FROM kullanici"), ("depo", "UPDATE stok SET miktar = 1"),
                 ("depo", "CALL sp_sevkiyat_iptal(1)"), ("gonullu", "CALL sp_stok_giris(1,1,1)")]
        for rol, komut in yasak:
            with self.subTest(rol=rol, komut=komut), self.assertRaises(psycopg.errors.InsufficientPrivilege):
                rolde(rol, komut)
        with baglan() as c, self.assertRaises(psycopg.errors.InsufficientPrivilege):
            c.execute("SELECT * FROM talep")


class Arayuz(unittest.TestCase):
    def test_sayfalar(self):
        for rol, yollar in {"koordinator": ["/", "/talepler", "/talepler/1", "/talepler/yeni", "/sevkiyatlar", "/stok", "/gonulluler"],
                            "depo": ["/", "/talepler", "/talepler/1", "/sevkiyatlar", "/stok", "/gonulluler"],
                            "gonullu": ["/", "/talepler", "/talepler/1", "/talepler/yeni"]}.items():
            i = Istemci(rol)
            for y in yollar:
                with self.subTest(rol=rol, yol=y):
                    kod, metin = i.get(y)
                    self.assertEqual(kod, 200)
                    self.assertNotIn("Kullanıcı adı", metin)
        self.assertEqual(Istemci("gonullu").get("/stok")[0], 403)
        self.assertEqual(Istemci("depo").get("/talepler/yeni")[0], 403)

    def test_maskeleme(self):
        self.assertIn("10000000001", Istemci("koordinator").get("/gonulluler")[1])
        metin = Istemci("depo").get("/gonulluler")[1]
        self.assertNotIn("10000000001", metin)
        self.assertIn("10*******01", metin)

    def test_yanlis_parola_ve_csrf(self):
        c = app.test_client()
        self.assertEqual(c.post("/giris", data={"kullanici": "depo"}).status_code, 400)
        i = Istemci("depo")
        self.assertEqual(i.c.post("/stok", data={"depo": 1}).status_code, 400)
        c.get("/giris")
        with c.session_transaction() as s:
            token = s["csrf"]
        y = c.post("/giris", data={"csrf": token, "kullanici": "depo", "parola": "yanlis"})
        self.assertIn("parola yanlış", y.get_data(as_text=True))

    def test_formlar(self):
        k = Istemci("koordinator")
        k.get("/")
        self.assertIn("en az bir malzeme", k.post("/talepler/yeni", bolge=1, aciliyet=3, aciklama="x")[1])
        metin = k.post("/talepler/yeni", bolge=1, aciliyet=3, aciklama="x", miktar_4=20)[1]
        no = re.search(r"Talep (\d+) oluşturuldu", metin)[1]
        cikis = (datetime.now() + timedelta(days=50)).strftime("%Y-%m-%dT%H:%M")
        ortak = dict(depo=1, arac=1, sofor=7, cikis=cikis, sure=3)
        self.assertIn("kalan ihtiyaç", k.post(f"/talepler/{no}/sevkiyat", **ortak, miktar_4=21)[1])
        self.assertIn("stoktan düşüldü", k.post(f"/talepler/{no}/sevkiyat", **ortak, miktar_4=5)[1])
        self.assertIn("Bu araç", k.post(f"/talepler/{no}/sevkiyat", **ortak, miktar_4=5)[1])
        self.assertIn("aktif sevkiyatı var", k.post(f"/talepler/{no}/iptal")[1])
        self.assertIn("Stok girişi kaydedildi", k.post("/stok", depo=1, malzeme=1, miktar=3)[1])
        g = dict(ad="Test", soyad="Kişi", tc_no="123", telefon="05000000099", gorev="saha")
        self.assertIn("11 haneli", k.post("/gonulluler", **g)[1])
        self.assertIn("Gönüllü eklendi", k.post("/gonulluler", **{**g, "tc_no": "10000000099"})[1])


if __name__ == "__main__":
    unittest.main()
