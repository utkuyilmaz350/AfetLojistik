"""Bağlantı ayarları .env dosyasından okunur (kur.py oluşturur)."""
from pathlib import Path

ENV = Path(__file__).with_name(".env")


def oku():
    if not ENV.exists():
        raise SystemExit("Önce kurulumu çalıştırın: python kur.py")
    satirlar = ENV.read_text(encoding="utf-8").splitlines()
    return dict(s.split("=", 1) for s in satirlar if "=" in s)
