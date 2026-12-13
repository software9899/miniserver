# patch — อัปเดตเรื่อยๆ

Release ที่ build ใหม่ทุกครั้งจะเพิ่มเข้ามาที่นี่ สร้างโดย `./scripts/build-mac.sh`

- `current.json` — ชี้ไป release ล่าสุดที่ผ่านการทดสอบ
- `releases/<version-build>/MiniServe.app` — แต่ละรุ่นแยกโฟลเดอร์ ไม่เขียนทับตัวที่กำลังรัน

อัปเดตเครื่องที่ติดตั้งแล้ว: ใน Launcher กด **เลือก Path เอง** แล้วเลือกโฟลเดอร์นี้
ไฟล์ build ในโฟลเดอร์นี้ไม่ถูก commit (ดู `.gitignore`)
