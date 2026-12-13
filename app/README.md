# app — ติดตั้งครั้งแรก

ไฟล์สำหรับติดตั้ง MiniServe บนเครื่องใหม่ สร้างโดย `./scripts/build-mac.sh`

- `MiniServe-Latest.pkg` / `MiniServe-Latest.zip` — ตัวติดตั้ง (Launcher + release ตั้งต้น)
- `MiniServe Launcher.app` — Launcher สำหรับรันจาก workspace (ติดตาม `../patch/current.json`)
- `SHA256SUMS.txt`, `release-info.json`

ติดตั้งครั้งเดียว อัปเดตต่อไปใช้โฟลเดอร์ `../patch` ไม่ต้องติดตั้ง `.pkg` ซ้ำ
ไฟล์ build ในโฟลเดอร์นี้ไม่ถูก commit (ดู `.gitignore`)
