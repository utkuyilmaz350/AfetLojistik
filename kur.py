"""Veritabanını, rolleri ve örnek verileri kurar.  Yeniden kurmak için: python kur.py --sifirla"""
import argparse
import getpass
import os
import secrets
from pathlib import Path

import psycopg
from psycopg import sql

from ayar import ENV

DB = "afetlojistik"
KLASOR = Path(__file__).parent / "db"
GRUPLAR = ["afet_koordinator", "afet_depo", "afet_gonullu"]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--host", default="localhost")
    p.add_argument("--port", default="5432")
    p.add_argument("--kullanici", default="postgres")
    p.add_argument("--sifirla", action="store_true", help=f"mevcut {DB} veritabanını silip baştan kurar")
    a = p.parse_args()
    parola = os.environ.get("PGPASSWORD") or getpass.getpass(f"PostgreSQL '{a.kullanici}' parolası: ")
    baglanti = dict(host=a.host, port=a.port, user=a.kullanici, password=parola)
    app_parola = secrets.token_urlsafe(24)

    with psycopg.connect(dbname="postgres", autocommit=True, **baglanti) as c:
        if c.execute("SELECT 1 FROM pg_database WHERE datname = %s", [DB]).fetchone():
            if not a.sifirla:
                raise SystemExit(f"{DB} zaten var. İçindeki verileri silip baştan kurmak için: python kur.py --sifirla")
            c.execute(sql.SQL("DROP DATABASE {} WITH (FORCE)").format(sql.Identifier(DB)))
        for rol in ["afet_sahip", *GRUPLAR, "afet_app"]:
            if not c.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", [rol]).fetchone():
                c.execute(sql.SQL("CREATE ROLE {} NOLOGIN").format(sql.Identifier(rol)))
        c.execute(sql.SQL("ALTER ROLE afet_app LOGIN NOINHERIT PASSWORD {}").format(sql.Literal(app_parola)))
        c.execute("GRANT afet_koordinator, afet_depo, afet_gonullu TO afet_app")
        c.execute(sql.SQL("CREATE DATABASE {} OWNER afet_sahip ENCODING 'UTF8' TEMPLATE template0").format(sql.Identifier(DB)))
        c.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(sql.Identifier(DB)))
        c.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO afet_app").format(sql.Identifier(DB)))

    with psycopg.connect(dbname=DB, **baglanti) as c:
        c.execute("SET ROLE afet_sahip")  # nesnelerin sahibi süper kullanıcı olmasın
        for ad in ["01_tablolar", "02_fonksiyonlar", "03_viewlar", "04_yetkiler", "05_ornek_veri"]:
            c.execute((KLASOR / f"{ad}.sql").read_text(encoding="utf-8"))
            print("tamam:", ad)

    ENV.write_text(f"DB_HOST={a.host}\nDB_PORT={a.port}\nDB_NAME={DB}\nDB_USER=afet_app\n"
                   f"DB_PASSWORD={app_parola}\nSECRET_KEY={secrets.token_hex(32)}\n", encoding="utf-8")
    print("Kurulum bitti. Başlatmak için: python app.py")


if __name__ == "__main__":
    main()
