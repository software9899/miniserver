# app — ติดตั้งครั้งเดียว แยกตามระบบปฏิบัติการ

| โฟลเดอร์ | สถานะ | ติดตั้งด้วย |
|---|---|---|
| `mac/` | ใช้งานได้ (Apple Silicon, macOS 13+) | `mac/MiniServe-Latest.pkg` (source อยู่ใน `mac/source/`) |
| `windows/` | ยังไม่มี | - |
| `linux/` | ยังไม่มี | - |

สิ่งที่ติดตั้งคือ **Launcher** (เปลือกนอก) ติดตั้งครั้งเดียวต่อเครื่อง Launcher จะอ่าน `patch/current.json` แล้วเปิดรุ่นล่าสุดให้ทุกครั้ง
เวลาอัปเดตไม่ต้องกลับมาติดตั้งจากโฟลเดอร์นี้ซ้ำ ให้ดูที่ `../patch/`

Build Mac: `./app/mac/source/scripts/build-mac.sh` จะได้ตัวติดตั้งใน `app/mac/` และ release ใหม่ใน `patch/`
