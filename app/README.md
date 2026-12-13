# app — ตัวแอป MiniServe (ติดตั้งครั้งเดียว)

Source ทั้งหมดของแอปอยู่ที่นี่: `macos/`, `portal/`, `scripts/`, `tests/`, `docs/`, `projects/`, `legacy/`, `VERSION`

Build: `./app/scripts/build-mac.sh` (หรือ `./app/scripts/deploy.sh` เพื่อ build แล้วเปิด Launcher)

- `dist/` — ไฟล์ติดตั้งเครื่องใหม่: `MiniServe-Latest.pkg/.zip`, `MiniServe Launcher.app`, `SHA256SUMS.txt`, `release-info.json`
- release ที่ build ใหม่ทุกครั้งไปอยู่ที่ `../patch/` ไม่ใช่ที่นี่

ติดตั้งครั้งเดียว อัปเดตต่อไปใช้โฟลเดอร์ `patch/` ไม่ต้องติดตั้ง `.pkg` ซ้ำ
