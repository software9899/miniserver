# app/windows — ตัวติดตั้ง Windows (ยังไม่มี)

โฟลเดอร์นี้เตรียมไว้สำหรับ source และตัวติดตั้ง MiniServe บน Windows ตอนนี้ยังไม่มีโค้ด แอปปัจจุบันเป็น macOS (Swift/SwiftUI) ใช้บน Windows ตรงๆ ไม่ได้

เมื่อทำจริงให้ใช้หลักเดียวกับ `app/mac`:
- ติดตั้ง Launcher ครั้งเดียวจากโฟลเดอร์นี้
- release ของ Windows ไปอยู่ใน `patch/` พร้อม pointer ของตัวเอง แยกจากของ Mac
