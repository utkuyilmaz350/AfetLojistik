"""AfetLojistik web arayüzü. İş kuralları ve yetkiler veritabanındadır; burası yalnızca çağırır ve gösterir."""
import hmac
import json
import secrets
from datetime import datetime
from functools import wraps

import psycopg
from flask import Flask, abort, flash, g, redirect, render_template, request, session, url_for
from psycopg import sql
from psycopg.rows import dict_row

from ayar import oku

AYAR = oku()
app = Flask(__name__)
app.secret_key = AYAR["SECRET_KEY"]
app.config.update(SESSION_COOKIE_SAMESITE="Lax", SESSION_COOKIE_HTTPONLY=True)

ROLLER = {"koordinator": "Koordinatör", "depo": "Depo sorumlusu", "gonullu": "Gönüllü"}
KISIT_MESAJI = {
    "ex_arac_cakisma": "Bu araç seçilen saatlerde başka bir sevkiyatta.",
    "ex_sofor_cakisma": "Bu şoför seçilen saatlerde başka bir sevkiyatta.",
    "uq_gonullu_tc": "Bu T.C. numarasıyla kayıtlı bir gönüllü var.",
    "ck_gonullu_tc": "T.C. numarası 11 haneli olmalı ve 0 ile başlamamalı.",
    "ck_gonullu_telefon": "Telefon 05 ile başlamalı ve 11 haneli olmalı.",
}


def baglan():
    return psycopg.connect(host=AYAR["DB_HOST"], port=AYAR["DB_PORT"], dbname=AYAR["DB_NAME"], user=AYAR["DB_USER"],
                           password=AYAR["DB_PASSWORD"], row_factory=dict_row, options="-c search_path=afet")


def db():
    """İstek başına tek işlem (transaction). Kullanıcının veritabanı rolüne geçer."""
    if "db" not in g:
        g.db = baglan()
        g.db.execute(sql.SQL("SET LOCAL ROLE {}").format(sql.Identifier("afet_" + session["rol"])))
        g.db.execute("SELECT set_config('afet.kullanici', %s, true)", [session["kullanici"]])
    return g.db


def sorgu(metin, *deger):
    return db().execute(metin, deger).fetchall()


def degistir(metin, *deger):
    """Yazma işlemini çalıştırır. Veritabanı reddederse nedenini gösterir ve None döndürür."""
    try:
        cur = db().execute(metin, deger)
        satir = cur.fetchone() if cur.description else {}
        g.db.commit()
        return satir
    except psycopg.Error as e:
        g.db.rollback()
        if e.sqlstate == "P0001":
            mesaj = e.diag.message_primary
        elif e.sqlstate == "42501":
            mesaj = "Rolünüzün bu işlem için yetkisi yok."
        else:
            mesaj = KISIT_MESAJI.get(e.diag.constraint_name, "Girilen değerler geçerli değil.")
            app.logger.warning("Veritabanı hatası %s (%s)", e.sqlstate, e.diag.constraint_name)  # satır içeriği kişisel veri olabilir
        flash(mesaj, "hata")
        return None


@app.teardown_appcontext
def kapat(_):
    if "db" in g:
        g.pop("db").close()


def rol_gerek(*roller):
    def sarici(f):
        @wraps(f)
        def ic(*a, **k):
            if "rol" not in session:
                return redirect(url_for("giris"))
            if roller and session["rol"] not in roller:
                abort(403)
            return f(*a, **k)
        return ic
    return sarici


@app.before_request
def csrf_kontrol():
    session.setdefault("csrf", secrets.token_hex(16))
    if request.method == "POST" and not hmac.compare_digest(session["csrf"], request.form.get("csrf", "")):
        abort(400)


@app.context_processor
def ortak():
    return {"rol": session.get("rol"), "rol_adi": ROLLER.get(session.get("rol")), "csrf": session.get("csrf")}


@app.template_filter("zaman")
def zaman(d):
    return d.astimezone().strftime("%d.%m.%Y %H:%M") if d else "-"


@app.template_filter("sayi")
def sayi(n):
    return f"{n:,.0f}".replace(",", ".")


@app.errorhandler(400)
@app.errorhandler(403)
@app.errorhandler(404)
def hata(e):
    mesaj = {400: "İstek geçersiz. Sayfayı yenileyip tekrar deneyin.", 403: "Rolünüzün bu sayfaya erişimi yok.",
             404: "Sayfa bulunamadı."}[e.code]
    return render_template("hata.html", mesaj=mesaj), e.code


def kalemler():
    """miktar_<malzeme_id> alanlarından prosedürlerin beklediği JSON'u üretir."""
    return json.dumps([{"malzeme_id": int(k[7:]), "miktar": int(v)} for k, v in request.form.items()
                       if k.startswith("miktar_") and k[7:].isdigit() and v.isdigit() and int(v) > 0])


@app.route("/giris", methods=["GET", "POST"])
def giris():
    if request.method == "POST":
        ad = request.form.get("kullanici", "").strip()
        with baglan() as c:
            rol = c.execute("SELECT fn_giris(%s, %s) AS rol", [ad, request.form.get("parola", "")]).fetchone()["rol"]
        if rol:
            session.clear()
            session.update(kullanici=ad, rol=rol)
            return redirect(url_for("panel"))
        flash("Kullanıcı adı veya parola yanlış.", "hata")
    return render_template("giris.html")


@app.post("/cikis")
def cikis():
    session.clear()
    return redirect(url_for("giris"))


@app.get("/")
@rol_gerek()
def panel():
    return render_template("panel.html",
        bekleyen=sorgu("SELECT * FROM v_bekleyen_talepler ORDER BY aciliyet DESC, olusturma LIMIT 6"),
        bolgeler=sorgu("SELECT * FROM v_bolge_karsilanma ORDER BY oran, bolge"),
        kritik=sorgu("SELECT * FROM v_kritik_stok ORDER BY toplam::numeric / kritik_seviye"))


@app.get("/talepler")
@rol_gerek()
def talepler():
    return render_template("talepler.html",
        talepler=sorgu("SELECT * FROM v_talep_ozet ORDER BY (durum = 'acik') DESC, aciliyet DESC, olusturma"))


@app.route("/talepler/yeni", methods=["GET", "POST"])
@rol_gerek("koordinator", "gonullu")
def talep_yeni():
    if request.method == "POST":
        f = request.form
        s = degistir("CALL sp_talep_olustur(%s::int, %s::int, %s::text, %s::jsonb, NULL)",
                     f.get("bolge"), f.get("aciliyet"), f.get("aciklama", ""), kalemler())
        if s:
            flash(f"Talep {s['p_talep']} oluşturuldu.", "tamam")
            return redirect(url_for("talep", no=s["p_talep"]))
        db_yenile()
    return render_template("talep_yeni.html", bolgeler=sorgu("SELECT * FROM bolge ORDER BY il, ad"),
        malzemeler=sorgu("SELECT m.*, k.ad AS kategori FROM malzeme m JOIN kategori k USING (kategori_id) ORDER BY k.ad, m.ad"))


def db_yenile():
    """rollback, SET LOCAL ayarlarını da geri alır; aynı istekte okumaya devam etmek için yeni bağlantı aç."""
    g.pop("db").close()


@app.get("/talepler/<int:no>")
@rol_gerek()
def talep(no):
    t = sorgu("SELECT * FROM v_talep_ozet WHERE talep_id = %s", no)
    if not t:
        abort(404)
    veri = {}
    if session["rol"] != "gonullu":
        veri = dict(
            sevkiyatlar=sorgu("SELECT * FROM v_sevkiyat_ozet WHERE talep_id = %s ORDER BY cikis DESC", no),
            depolar=sorgu("SELECT * FROM depo ORDER BY ad"), araclar=sorgu("SELECT * FROM arac ORDER BY kapasite_kg, plaka"),
            soforler=sorgu("SELECT * FROM v_gonullu_maskeli WHERE gorev = 'sofor' ORDER BY ad"),
            stok={(s["malzeme_id"], s["depo_id"]): s["miktar"] for s in sorgu("SELECT * FROM stok")},
            simdi=datetime.now().strftime("%Y-%m-%dT%H:%M"))
    return render_template("talep.html", t=t[0],
        kalemler=sorgu("SELECT * FROM v_talep_kalem_durum WHERE talep_id = %s ORDER BY malzeme", no), **veri)


@app.post("/talepler/<int:no>/iptal")
@rol_gerek("koordinator")
def talep_iptal(no):
    if degistir("CALL sp_talep_iptal(%s::int)", no) is not None:
        flash("Talep iptal edildi.", "tamam")
    return redirect(url_for("talep", no=no))


@app.post("/talepler/<int:no>/sevkiyat")
@rol_gerek("koordinator", "depo")
def sevkiyat_yeni(no):
    f = request.form
    try:
        cikis = datetime.fromisoformat(f.get("cikis", "")).astimezone()
    except ValueError:
        abort(400)
    s = degistir("CALL sp_sevkiyat_olustur(%s::int, %s::int, %s::int, %s::int, %s::timestamptz, %s::int, %s::jsonb, NULL)",
                 no, f.get("depo"), f.get("arac"), f.get("sofor"), cikis, f.get("sure"), kalemler())
    if s:
        flash(f"Sevkiyat {s['p_sevkiyat']} oluşturuldu, malzeme stoktan düşüldü.", "tamam")
    return redirect(url_for("talep", no=no))


@app.get("/sevkiyatlar")
@rol_gerek("koordinator", "depo")
def sevkiyatlar():
    return render_template("sevkiyatlar.html", sevkiyatlar=sorgu("SELECT * FROM v_sevkiyat_ozet ORDER BY cikis DESC"))


@app.post("/sevkiyatlar/<int:no>/<islem>")
@rol_gerek("koordinator", "depo")
def sevkiyat_islem(no, islem):
    if islem not in ("teslim", "iptal"):
        abort(404)
    if degistir(sql.SQL("CALL {}(%s::int)").format(sql.Identifier("sp_sevkiyat_" + islem)), no) is not None:
        flash("Sevkiyat teslim edildi." if islem == "teslim" else "Sevkiyat iptal edildi, malzeme depoya geri yazıldı.", "tamam")
    return redirect(url_for("sevkiyatlar"))


@app.route("/stok", methods=["GET", "POST"])
@rol_gerek("koordinator", "depo")
def stok():
    if request.method == "POST":
        f = request.form
        if degistir("CALL sp_stok_giris(%s::int, %s::int, %s::int)", f.get("depo"), f.get("malzeme"), f.get("miktar")) is not None:
            flash("Stok girişi kaydedildi.", "tamam")
        return redirect(url_for("stok"))
    return render_template("stok.html", depolar=sorgu("SELECT * FROM depo ORDER BY ad"),
        malzemeler=sorgu("SELECT * FROM malzeme ORDER BY ad"),
        stok={(s["malzeme_id"], s["depo_id"]): s["miktar"] for s in sorgu("SELECT * FROM stok")},
        hareketler=sorgu("""SELECT h.*, d.ad AS depo, m.ad AS malzeme FROM stok_hareket h JOIN depo d USING (depo_id)
                            JOIN malzeme m USING (malzeme_id) ORDER BY hareket_id DESC LIMIT 15"""))


@app.route("/gonulluler", methods=["GET", "POST"])
@rol_gerek("koordinator", "depo")
def gonulluler():
    if request.method == "POST":
        f = request.form
        if degistir("INSERT INTO gonullu (ad, soyad, tc_no, telefon, gorev) VALUES (%s, %s, %s, %s, %s)",
                    *(f.get(k, "").strip() for k in ("ad", "soyad", "tc_no", "telefon", "gorev"))) is not None:
            flash("Gönüllü eklendi.", "tamam")
        return redirect(url_for("gonulluler"))
    kaynak = "gonullu" if session["rol"] == "koordinator" else "v_gonullu_maskeli"
    return render_template("gonulluler.html", kaynak=kaynak,
        gonulluler=sorgu(sql.SQL("SELECT * FROM {} ORDER BY ad, soyad").format(sql.Identifier(kaynak))))


if __name__ == "__main__":
    app.run(host="127.0.0.1", port=5000)
