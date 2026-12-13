# landing — หน้าเว็บธุรกิจสำหรับหาลูกค้า

หน้า Landing page แบบ static (HTML/CSS) สำหรับแนะนำบริการ MiniServe Cloud แสดงแพ็กเกจ แล้วพาคนไปสมัครใช้งาน

- `index.html`, `style.css` — หน้าเว็บ
- `config.js` — **ตั้ง URL ของ Customer Portal ก่อนเปิดให้คนทั่วไปเข้า**

## สมัครใช้งานทำงานอย่างไร

หน้านี้ไม่มีระบบสมาชิกของตัวเอง ปุ่ม "สมัครใช้งาน" ทุกปุ่มลิงก์ไปที่ Customer Portal (`<PORTAL_URL>/#register` เปิดแท็บสมัครสมาชิกให้ทันที) การสมัคร เลือกแพ็กเกจ แจ้งโอน และอนุมัติ ทำใน Portal ซึ่งอยู่ในตัวแอป (`app/mac/source/portal/web`)

## เปิดหน้านี้ให้คนอื่นเห็น

1. แก้ `config.js` ให้ `MINISERVE_PORTAL_URL` เป็น URL สาธารณะของ Portal เช่นโดเมนที่ตั้งผ่าน Cloudflare Tunnel ค่าเริ่มต้น `127.0.0.1` ใช้ได้แค่บน Mac เครื่องนั้น
2. ใน MiniServe → **Hosting** เพิ่มเว็บและเลือกโฟลเดอร์ `landing/` นี้ หรือนำไปฝากที่ static hosting อื่นได้
3. ราคาและรายละเอียดแพ็กเกจในหน้านี้เขียนไว้ตรงๆ ถ้าแก้ `PortalPlan` ใน `app/mac/source/macos/Portal.swift` ต้องแก้ `index.html` ให้ตรงกันด้วย
