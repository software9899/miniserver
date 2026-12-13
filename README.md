# MiniServe 0.8.0 — Native Hosting for Mac

> 📖 คู่มือการใช้งานแบบอ่านง่าย: เปิด [`instruction/index.html`](instruction/index.html) ด้วยเบราว์เซอร์

แอป macOS สำหรับเปิดเว็บไซต์บน Mac, map หลายโดเมน, แชร์ URL ผ่านฮอตสปอต และอัปเดตจาก path โดยไม่ติดตั้งซ้ำ ไม่ใช้ Docker

รองรับ Apple Silicon และ macOS 13 ขึ้นไป รันเว็บไซต์ **Static HTML/CSS/JavaScript และ React/Vue ที่ build แล้ว** ยังไม่ใช่ runtime สำหรับ PHP, Node backend, Python backend หรือฐานข้อมูล

## โครงสร้าง: app (ติดตั้งครั้งเดียว), patch (อัปเดตเสมอ), landing (หาลูกค้า)

```text
miniserver/
  app/                ติดตั้งครั้งเดียว แยกตามระบบปฏิบัติการ
    mac/              macOS (ใช้งานได้แล้ว)
      MiniServe-Latest.pkg   ← ดับเบิลคลิกตัวนี้เพื่อติดตั้งบน Mac (มีหลัง build)
      MiniServe Launcher.app, MiniServe-Latest.zip, SHA256SUMS.txt
      source/         source code ของแอป Mac (macos/, portal/, scripts/, tests/ ...)
    windows/          ยังไม่มี (เตรียมโฟลเดอร์ไว้)
    linux/            ยังไม่มี (เตรียมโฟลเดอร์ไว้)
  patch/              ที่เดียวสำหรับอัปเดต แอปมาอ่านที่นี่ทุกครั้ง
    current.json      บอกว่ารุ่นล่าสุดคือรุ่นไหน
    releases/<version-build>/MiniServe.app
  landing/            หน้าเว็บธุรกิจ แนะนำบริการ แพ็กเกจ และปุ่มสมัครใช้งาน
    index.html, style.css, config.js (ตั้ง URL ของ Customer Portal)
  instruction/        คู่มือการใช้งาน (เปิด instruction/index.html ด้วยเบราว์เซอร์)
```

**app = เปลือกนอก ติดตั้งครั้งเดียว** ติดตั้งจาก `app/<ระบบ>/` บนแต่ละเครื่อง (ตอนนี้มีเฉพาะ Mac) สิ่งที่ติดตั้งคือ **Launcher** ซึ่งแทบไม่ต้องเปลี่ยน หน้าที่ของมันคือหารุ่นล่าสุดแล้วเปิดให้

**patch = ตัวงานด้านใน อัปเดตได้เรื่อยๆ** ทุกครั้งที่ build รุ่นใหม่ release ใหม่จะถูกเพิ่มใน `patch/releases/` และ `current.json` จะชี้ไปรุ่นนั้น (หลังผ่านทดสอบแล้วเท่านั้น) หน้าจอทั้งหมดที่ผู้ใช้เห็นข้างใน (หน้า Hosting, Network, Customer Portal ฯลฯ) อยู่ใน release นี้

```text
ติดตั้ง app ครั้งเดียว ──► Launcher เปิดทุกครั้ง
                              │ อ่าน patch/current.json
                              ▼
                         มีรุ่นใหม่? ── ใช่ ──► เปิดรุ่นใหม่ หน้าจอด้านในเปลี่ยนตาม
                              │                 (เปิดไม่สำเร็จ → กลับรุ่นที่เคยใช้ได้)
                              └── ไม่ ──► เปิดรุ่นเดิม
```

ผลคือ **ติดตั้ง app ครั้งเดียว** เวลามีอัปเดตไม่ต้องติดตั้ง `.pkg` ซ้ำ แค่วาง release ใหม่ใน `patch/` แล้ว Quit แอปเดิมและเปิดผ่าน Launcher อีกครั้ง ข้อมูลเว็บและ config อยู่ที่ `~/Library/Application Support/MiniServe/` ไม่ถูกแตะ

**ข้อจำกัดตอนนี้ (ต้องรู้)**
- Launcher อ่าน `patch/` จากโฟลเดอร์ในเครื่องหรือโฟลเดอร์ที่ผู้ใช้เลือก (**เลือก Path เอง**) เช่นโฟลเดอร์แชร์ ยัง**ไม่ได้ดาวน์โหลด patch จากอินเทอร์เน็ตเอง** ถ้าต้องการอัปเดตผ่านเน็ตต้องเพิ่ม update server + ตรวจลายเซ็นก่อน
- เครื่องที่ติดตั้งจาก `.pkg` และไม่ได้ชี้ไปที่ `patch/` จะใช้ release ที่มากับตัวติดตั้ง (คัดลอกไว้ที่ `~/Library/Application Support/MiniServe/updates/`) จนกว่าจะเลือก Path มาที่ `patch/`
- release ใน `patch/` ตอนนี้เป็นของ Mac เท่านั้น เมื่อมี Windows/Linux แต่ละระบบต้องมี pointer ของตัวเองใน `patch/` เพราะไฟล์แอปใช้ข้ามระบบไม่ได้
- Launcher ใน `app/mac/` หา `patch/current.json` ที่ชั้นบนสุดของ repo ให้อัตโนมัติ

**landing = หน้าเว็บสำหรับหาลูกค้า** หน้า static แนะนำบริการและแพ็กเกจ (Starter 99 / Pro 299 บาท ต่อ 30 วัน) ปุ่มสมัครพาไปที่ Customer Portal (`/#register`) ซึ่งเป็นที่สมัครสมาชิก เลือกแพ็กเกจ และแจ้งโอนจริง ก่อนเปิดให้คนภายนอกเข้า ต้องตั้ง URL สาธารณะของ Portal ใน `landing/config.js` แล้วเอา `landing/` ไปเปิดเป็นเว็บผ่าน Hosting ของ MiniServe หรือ static hosting อื่น ดู `landing/README.md`

## แก้พอร์ตชนใน 0.5.1

พอร์ต Portal เปลี่ยนจาก 8090/8091 เป็น **18090/18091** เพื่อไม่ใช้พอร์ตเดียวกับบริการเดิมในเครื่อง และเปลี่ยนพอร์ตทั้งคู่ได้จากหน้า Customer Portal การตั้งค่าเก่าที่ไม่มีหมายเลขพอร์ตจะย้ายไปค่าใหม่อัตโนมัติ ข้อมูลบัญชี/เว็บเดิมอยู่ที่เดิม

กดเริ่มแล้วรอข้อความ **ตรวจยืนยัน URL แล้ว** จากนั้นกด **เปิดเว็บ Customer Portal** แอปตรวจรหัสเฉพาะ instance ทั้งสอง endpoint ก่อนแสดงว่าพร้อมใช้งาน และตรวจซ้ำก่อนเปิด browser หากพอร์ตชนหรือได้หน้าเว็บของบริการอื่น จะไม่เปิดลิงก์และไม่หยุดบริการนั้น

## Subscription lifecycle in 0.8.0

Includes prorated upgrades with unchanged expiry, prepaid next-period downgrades, 30-day renewals, cancellation at the end of paid service, resume before expiry, reactivation by a new approved purchase, and cancellation of unpaid orders. Downgrade quotas are checked without deleting customer files. All paid changes still require manual bank-transfer approval.

The Mac app also includes a local-owner-only test account reset with a recovery backup; verified paid accounts and administrators cannot be wiped this way. Schema 3 preserves schema 2 paid subscriptions. See [the complete Thai guide](app/mac/source/docs/CUSTOMER-PORTAL.md) for pricing, timing and limitations.

## Customer Portal 0.6.0

Manual bank transfer: customer creates an order, sees the receiving bank account, reports the transfer, then an administrator checks the actual bank statement and approves activation. The old payment simulator is disabled. Configure the real receiving account and create an admin from the Mac app before accepting orders.

The customer dashboard shows storage used, total quota, remaining space, percentage and per-site current/history bytes. Existing simulated orders are labelled as legacy; their entitlements are removed without deleting users or website files. Portal data migrates to schema 2 and is not compatible with the 0.5.x Portal.

Open **Customer Portal** in MiniServe, start it, wait for local identity verification, then open `http://127.0.0.1:18090`. See [the Thai Customer Portal guide](app/mac/source/docs/CUSTOMER-PORTAL.md) for the complete bank-review workflow, migration and current limitations. Bank verification is manual; no transfer is initiated or automatically confirmed by MiniServe.

## เริ่มใช้งาน

**ติดตั้งครั้งแรก:** เปิด `app/mac/MiniServe-Latest.pkg` แล้วเปิด MiniServe จาก Applications ตัวติดตั้งรวม Launcher และ release ปัจจุบัน เมื่อเปิดครั้งแรก Launcher จะคัดลอก release ไปยังพื้นที่ผู้ใช้ จึงอัปเดตภายหลังได้โดยไม่ต้องใช้สิทธิ์เขียน Applications

Launcher 1.2 เปิดโหมด **เลือก Path รุ่นล่าสุดอัตโนมัติ** เป็นค่าเริ่มต้น โดยอ่าน `current.json` ข้าง Launcher หรือในพื้นที่อัปเดตของผู้ใช้ ไม่ติดอยู่กับ path รุ่นเก่าที่เคยบันทึกไว้ หากต้องการแหล่งอื่นให้กด **เลือก Path เอง** การอัปเดตยังต้องมี release ใหม่ในแหล่งนั้น และต้อง Quit engine รุ่นเดิมก่อนสลับรุ่น

**ถ้าใช้จาก source อยู่แล้ว:** เปิด `app/mac/MiniServe Launcher.app` ตัวเดิม Launcher จะโหลด `patch/current.json` เอง และกดเปิด MiniServe ไม่ต้องติดตั้ง `.pkg` ใหม่ หาก Launcher รุ่นเก่ายังเปิดอยู่ให้ปิดก่อน

ข้อมูลเว็บ/config เดิมยังอยู่ที่ `~/Library/Application Support/MiniServe/` การเปลี่ยนเวอร์ชันไม่ได้ย้ายหรือลบเว็บไซต์เดิม

1. กด **Start Server**
2. เพิ่ม Hosting เลือกโฟลเดอร์ที่มี `index.html` เช่น `dist` หรือ `build`
3. เลือกเว็บหลักสำหรับการเข้าผ่าน IP
4. หากต้องการให้คนทั่วไปเข้า เลือก **Network & Domains → Public URL**
5. รอสถานะตรวจ URL ผ่าน แล้วคัดลอกลิงก์จากหน้า Hosting หรือ Public URL

ตัวติดตั้งเผยแพร่เพียง **MiniServe-Latest.pkg และ MiniServe-Latest.zip** ซึ่งเป็นรุ่นเดียวกัน ดูเลขเวอร์ชัน/build ID ได้ใน `app/mac/release-info.json`, Launcher และตัวแอป ไฟล์ release ภายในยังเก็บแยกเพื่อไม่เขียนทับเวอร์ชันที่กำลังรัน

## แผนปรับปรุงที่นำมาใช้ใน 0.4.0

| ส่วน | ปัญหาเดิม | สิ่งที่เปลี่ยน | วิธีตรวจ |
|---|---|---|---|
| URL สำหรับผู้ใช้ทั่วไป | IP ภายในถูกเข้าใจว่าเป็นลิงก์สาธารณะ | หน้า Hosting แสดง public URL/status โดยตรง ปุ่ม copy เปิดเมื่อ origin proof ผ่าน | ตรวจ URL ผ่าน Tunnel และทดสอบจากอีกเครือข่าย |
| Tunnel | Helper หยุดแล้วต้องเปิดเองทุกครั้ง | retry สูงสุด 5 ครั้งพร้อม backoff, ยกเลิก retry เมื่อ Stop, auto-start เป็นตัวเลือก | lifecycle tests ด้วย helper จริงที่ไม่มี network |
| โดเมนถาวร | มีแต่ Quick Tunnel | Named Tunnel พร้อม hostname, token ใน Keychain และบันทึก preferences โดยไม่ใส่ token | unit tests ของ config/arguments; live ต้องใช้ token ของเจ้าของ |
| อัปเดต | ตรวจแค่ลายเซ็นไฟล์ ไม่รู้ว่าเปิดได้ไหม | build ID, startup receipt หลัง local HTTP proof, last-good release, rollback เมื่อเปิดไม่สำเร็จ | release/path tests; GUI launch/rollback ต้องทดสอบบน Mac |
| ตัวติดตั้ง | Installer กับ Launcher เป็นคนละทางเข้า | Installer ติดตั้ง Launcher พร้อม bootstrap release; อัปเดตอยู่ในพื้นที่ผู้ใช้ | ตรวจ package payload และ bootstrap/path tests |
| Backup | ไม่ตรวจข้อมูลเสีย, retry เมื่อผิดพลาดถี่, ไม่มี retention | ตรวจพื้นที่, SHA256 รายไฟล์, last-attempt/backoff, จำนวนที่เก็บเป็นตัวเลือก | corruption/restore/retention tests |
| Logs/ความปลอดภัย | Log หายเมื่อปิด, อาจมี query ลับ | เก็บ log หมุนไฟล์, redact token/query, export diagnostics | privacy/durability tests |
| HTTP file access | ต้องระวัง symlink เปลี่ยนระหว่างตรวจและเปิด | เปิดแต่ละ path component ด้วย `openat`/`O_NOFOLLOW`, ตรวจ regular file, จำกัด request framing | traversal/symlink/header tests |
| Release process | Build ไม่ได้บังคับรันทดสอบทั้งหมด | ต้องผ่าน core, release, lifecycle และ pipeline tests ก่อนเปลี่ยน `current.json` | build ล้มเหลวต้องคง pointer เดิม |

## Quick Tunnel: แชร์จากฮอตสปอตโดยไม่ต้องมีโดเมน

เลือก **ลิงก์ชั่วคราว** และเว็บที่ต้องการ กด **เปิดแชร์และสร้าง URL** ครั้งแรกแอปดาวน์โหลด cloudflared จาก Cloudflare/GitHub ประมาณ 20 MB และตรวจ SHA256 ก่อนรัน ไม่มี Docker หรือหน้าต่างแอปอื่นให้เปิด

ได้ URL แบบ `https://….trycloudflare.com` ผู้ที่มีลิงก์เข้าดูเว็บที่เลือกได้ ลิงก์เปลี่ยนเมื่อสร้าง Quick Tunnel ใหม่ เหมาะกับการทดลองและแชร์ชั่วคราว ไม่มี uptime guarantee จาก Quick Tunnel

MiniServe ใช้รหัสสุ่มตรวจ URL ผ่าน Cloudflare กลับมาถึงเว็บที่เลือก ตรวจซ้ำทุก 30 วินาที ปุ่มคัดลอก URL จะไม่แสดงว่าพร้อมแชร์เมื่อการตรวจครั้งล่าสุดล้มเหลว การตรวจนี้ไม่ใช่หลักฐานว่าเข้าถึงได้จากทุกประเทศ/เครือข่าย

หากเชื่อมต่อล้มเหลว จะเว้นระยะ 2, 4, 8, 16, 30 วินาทีและลองใหม่สูงสุด 5 ครั้งต่อช่วงที่ล้มเหลว หลังเชื่อมสำเร็จจะเริ่มนับใหม่เมื่อเกิดเหตุการณ์ถัดไป สามารถปิดการ retry ได้ ตัวเลือก auto-start ปิดไว้เป็นค่าเริ่มต้น

[Quick Tunnels — Cloudflare](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/)

## Named Tunnel: ใช้โดเมนถาวร

1. สร้าง remotely-managed Tunnel ในบัญชี Cloudflare ของคุณ
2. ตั้ง Published hostname เช่น `www.example.com` ให้ service เป็น `http://127.0.0.1:8088` หรือพอร์ต HTTP ที่ตั้งใน MiniServe
3. ในแอปเลือก **โดเมนถาวร / Named Tunnel**, เลือกเว็บ, กรอก hostname และ token
4. กดบันทึกแล้วเปิดแชร์ รอการตรวจ public URL ผ่าน

Token เก็บใน **macOS Keychain** ส่งให้ helper ผ่าน environment `TUNNEL_TOKEN` ไม่ใส่ใน command arguments, config JSON, backup หรือ diagnostics การลบ token ทำได้จากหน้าตั้งค่าเมื่อปิด Tunnel แล้ว

แอปไม่สร้างบัญชี Cloudflare, ไม่ซื้อโดเมน และไม่แก้ DNS ในบัญชีให้โดยอัตโนมัติ ต้องกำหนด ingress/hostname ของ Named Tunnel ให้ถูกต้องก่อน การมี token อย่างเดียวไม่ยืนยันว่า DNS และ routing สำเร็จ

ชื่อโดเมนที่ใช้ตรวจสุขภาพผูกกับเว็บที่เลือก เว็บอื่นสามารถเพิ่มโดเมนใน Hosting และเพิ่ม Published hostname ใน Named Tunnel เดียวกันให้ชี้ service เดียวกันได้ Host header เป็นตัวเลือกเว็บไซต์ จึงไม่ควรตั้ง Host-header override ของ Cloudflare เป็นชื่ออื่น

[Named Tunnel tokens — Cloudflare](https://developers.cloudflare.com/tunnel/reference/tunnel-tokens/)

## การหยุดและเปิดต่อเนื่อง

- ปิดเฉพาะหน้าต่าง: เว็บและ Tunnel ยังทำงาน
- Stop Server: หยุดเว็บและ Tunnel พร้อมยกเลิก retry ที่รออยู่
- Quit แอป: หยุดเว็บและ helper; มีหน้าต่างยืนยันสำหรับการใช้งานปกติ
- หากพักหรือนำเว็บที่แชร์ออก Tunnel ที่เลือกเว็บนั้นจะหยุด
- การเปลี่ยนพอร์ตขณะรันจะเริ่ม server ใหม่ หากเริ่มไม่ได้จะพยายามกลับไปใช้ค่าเดิม
- Auto-start Tunnel เปิดได้ใน Public URL ต้องมีเว็บที่เลือกเปิดใช้งาน และ token หากใช้ Named Tunnel
- เริ่มเมื่อเข้า macOS ควรตั้งที่ **Launcher** เพื่ออ่าน release ปัจจุบัน ไม่ผูก Login Item กับไฟล์รุ่นเก่า
- ต้องเข้าสู่บัญชี macOS หลังรีบูต รุ่นนี้ยังไม่ใช่ daemon ที่ทำงานก่อนล็อกอิน และไม่ได้เปิด automatic login หรือเปลี่ยน FileVault
- เมนูตั้งค่าไม่ให้หลับเรียกหน้าขอสิทธิ์ผู้ดูแลของ macOS ก่อนเปลี่ยน sleep/autorestart

## อัปเดตจาก Path และ rollback

Launcher รับโฟลเดอร์ที่มี `current.json`, ตัวไฟล์ manifest หรือ `.app` โดยตรง แต่โหมดที่ติดตามเวอร์ชันใหม่อัตโนมัติควรเลือกโฟลเดอร์/manifest แทน path ของ `.app` รุ่นเดียว

```text
Installer ครั้งแรก → Launcher ที่คงเดิม
                       ↓ current.json
                    releases/<version-build>/MiniServe.app
                       ↓ ตรวจ local HTTP แล้วส่ง startup receipt
                    บันทึก last-good release
```

Build จะสร้าง path ใหม่ทุกครั้งและไม่เขียนทับตัวที่กำลังรัน Manifest ระบุทั้ง version, build ID และ relative path โดยตรวจว่า path อยู่ใน release root และลายเซ็นครบ

หลังเปิดแอป Launcher รอ startup receipt ที่มี token เฉพาะครั้ง, เวอร์ชัน และ PID ตรงกัน สำหรับ server ที่ auto-start ต้องผ่าน local HTTP proof ก่อน ถ้าตั้งไม่ให้ auto-start จะยืนยันเฉพาะว่า config/app เริ่มได้ ไม่อ้างว่าเว็บกำลังให้บริการ

หากไม่ผ่านภายในประมาณ 60 วินาที Launcher จะพยายามปิดรุ่นที่เริ่มไม่สำเร็จ แล้วกลับไป last-good release ถ้ามี จะไม่ force quit แอปที่ยังไม่ยอมปิด และไม่บันทึกรุ่นเก่าที่ไม่มี receipt support เป็น last-good หากรุ่นแรกยังไม่เคยสำเร็จ จะไม่มีรุ่นให้ rollback และแสดงข้อผิดพลาด

Rollback รุ่นนี้ใช้ config schema เดิมที่เข้ากันได้ ไม่ได้เป็นระบบย้ายฐานข้อมูลหรือย้อน schema แบบทั่วไป เมื่อมี schema ใหม่ในอนาคตต้องเพิ่ม migration/rollback ของข้อมูลก่อนปล่อยรุ่นนั้น

หน้า Launcher มี **ลองรุ่นล่าสุดอีกครั้ง** และ **เลือกเวอร์ชันก่อนหน้า** เปิด auto-open ได้ และกด Option ค้างขณะเปิด Launcher เพื่อกลับมาหน้าตั้งค่า

ถ้า `.pkg` รุ่นเก่าติดตั้งแอปโดยตรงไว้ใน Applications ให้ติดตั้ง 0.4.0 ครั้งเดียวเพื่อเปลี่ยนเป็น Launcher จากนั้นอัปเดตผ่าน path ได้ รุ่นที่รันจาก workspace อยู่แล้วใช้ Launcher ใน `app/mac/` ต่อได้เลย

## Static Hosting และเส้นทางตรง

ทุกเว็บใช้ HTTP port เดียว เลือกเว็บจาก Host header เว็บหลักใช้เมื่อเข้าผ่าน IP ส่วนโดเมนที่ไม่ได้กำหนดตอบ 404

- บน Mac: `http://127.0.0.1:8088`
- ใน LAN: `http://LAN-IP-ของ-Mac:8088`
- เส้นทางตรงจากอินเทอร์เน็ต: Public IP + Router forward TCP 80 → Mac:8088 + Firewall
- DNS A records ต้องชี้ Public IP สำหรับเส้นทางตรง; การใช้ Tunnel ไม่ต้องตั้ง Port Forward
- Public IP ที่ตรวจพบอาจเป็น IP ร่วมของ ISP/CGNAT ไม่ได้ยืนยัน inbound access

เลือกเฉพาะโฟลเดอร์ public/build สำหรับให้คนอื่นอ่าน ไม่เลือก repository ทั้งชุดหรือ home directory ระบบไม่แสดง directory listing, ไม่ให้เข้าถึง dotfiles และไม่ตาม symlink ขณะเปิดไฟล์ มี SPA fallback เป็นตัวเลือก

เซิร์ฟเวอร์รับ GET/HEAD จำกัด headers 16 KB และ connection พร้อมกัน 64 รายการ ไม่รองรับ upload endpoint, WebSocket, HTTP Range, backend process management หรือฐานข้อมูล ตัวเลขเหล่านี้เป็นขอบเขต implementation ไม่ใช่ผล benchmark

## HTTPS แบบตรง

นำเข้า certificate/private key แบบ `.p12`/`.pfx`, เปิด HTTPS และตั้ง Router TCP 443 → Mac:8443 Certificate ต้องเชื่อถือได้และครอบคลุมทุกโดเมนที่ใช้งาน (SAN/wildcard) รหัสผ่านเก็บใน Keychain

ยังไม่มีการออก/ต่ออายุ certificate หรือ redirect HTTP→HTTPS อัตโนมัติ หากใช้ public URL ผ่าน Cloudflare Tunnel ไม่ต้องนำเข้า .p12 เพื่อใช้ HTTPS ที่ Cloudflare

## Backup และการกู้คืน

- สำรอง config, domain mappings และไฟล์ทุกโฟลเดอร์เว็บ ตั้งรายวันขณะแอปเปิดอยู่ได้
- ตรวจพื้นที่ว่างก่อนสำรองและสร้าง SHA256 manifest รายไฟล์ เมื่อกู้คืนจะปฏิเสธ backup ใหม่ที่ checksum ไม่ตรง
- รองรับ backup รุ่นเก่าที่ไม่มี checksum แต่ไม่ถือว่าผ่านการตรวจ integrity
- ก่อน restore สำรองปัจจุบันก่อน และกู้ไฟล์ไปโฟลเดอร์ใหม่ ไม่ทับต้นฉบับ จากนั้นหยุดไว้ให้ผู้ใช้ตรวจ config และกด Start
- ระหว่างสำรองควรหยุดแก้ไขไฟล์ต้นฉบับ เป็น file copy ไม่ใช่ atomic filesystem/database snapshot
- ไม่รองรับ symlink ใน snapshot และไม่รวมฐานข้อมูลภายนอก, .p12, Keychain, Tunnel token, logs หรือข้อมูล Docker เก่า
- กำหนดจำนวน backup ที่เก็บได้ **ค่าเริ่มต้น 0 = ไม่ลบอัตโนมัติ** เมื่อเลือกจำนวน จะลบเฉพาะ backup เก่าหลังสร้างชุดใหม่สำเร็จ
- ความล้มเหลวของงานอัตโนมัติถูกบันทึกและเว้นระยะ retry เพิ่มขึ้น สูงสุด 6 ชั่วโมง ไม่ลองทุกนาที
- Backup อยู่บน Mac เครื่องเดียวกัน ควรคัดลอกไปดิสก์อื่น
- มี config ก่อนหน้าที่ `config.json.previous` หากโหลด config ไม่สำเร็จ ใช้ปุ่มกู้ configuration ก่อนหน้า แอปเก็บสำเนาไฟล์เสียไว้ก่อนกู้

## Logs และรายงานปัญหา

เก็บ access/event logs ลงดิสก์ หมุนที่ประมาณ 2 MB สูงสุด 4 ไฟล์ และแสดง 500 รายการล่าสุดใน UI ไม่บันทึก query strings ของ HTTP requests และ redact รูปแบบ token/password/secret ที่รู้จัก

แอปไม่มีปุ่มส่งออกรายงานหรือเปิดโฟลเดอร์ข้อมูล หากต้องการดู log ให้เปิด `~/Library/Application Support/MiniServe/native-v2/logs/` ใน Finder เอง

## โฟลเดอร์ข้อมูล

```text
~/Library/Application Support/MiniServe/
  projects/                    เว็บตัวอย่าง/โปรเจกต์เดิม
  updates/                     releases ของการติดตั้งผ่าน Launcher
  launch-receipts/              startup handshake ชั่วคราว
  native-v2/
    config.json                config schema 2 ใช้ต่อจากรุ่นเดิม
    config.json.previous       config ก่อนหน้าที่อ่านได้
    tunnel-settings.json       preferences; ไม่มี token
    maintenance.json           สถานะ backup/retention/retry
    certificate.p12            ถ้านำเข้า HTTPS แบบตรง
    backups/                   snapshots
    restored/                  ไฟล์ที่กู้คืนแยกจากต้นฉบับ
    logs/                      logs ที่หมุนอัตโนมัติ
    tools/cloudflared-*/       helper ที่ตรวจ SHA256 แล้ว
```

## Build และ verification

```sh
./app/mac/source/scripts/test-all.sh /absolute/path/to/a/signed/MiniServe.app
./app/mac/source/scripts/build-mac.sh
./app/mac/source/scripts/deploy.sh
```

Build ต้องใช้ macOS + Xcode Command Line Tools, Node.js สำหรับทดสอบ frontend logic และ Python 3 สำหรับสคริปต์ build เท่านั้น ผู้ติดตั้งแอปไม่ต้องติดตั้ง development tools ทุก build ต้องผ่าน tests ก่อน publish pointer และ installer เก็บไว้เฉพาะรุ่นล่าสุด `MiniServe-Latest.pkg/.zip`

สำหรับตรวจ network smoke test บนเครื่องที่เปิด listener ได้:

```sh
MINISERVE_NETWORK_TESTS=1 ./app/mac/source/scripts/test-all.sh /absolute/path/to/a/signed/MiniServe.app
```

ค่าเริ่มต้นเซ็น ad hoc สำหรับใช้ภายใน ยังไม่ใช่ Developer ID/notarized release หากมี credentials สามารถตั้ง `MINISERVE_SIGNING_IDENTITY`, `MINISERVE_INSTALLER_IDENTITY`, `MINISERVE_NOTARY_PROFILE` เพื่อใช้ pipeline signing/notarization ได้ แต่ยังไม่ได้ดำเนินการในเซสชันนี้

[Apple: notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## เกณฑ์ตรวจบนเครื่องจริงก่อนใช้งานต่อเนื่อง

| การทดสอบ | เกณฑ์ผ่าน | หลักฐานปัจจุบัน |
|---|---|---|
| Local/LAN hosting | เปิดหน้าเว็บและไฟล์ assets จาก Mac และอีกเครื่องได้ | ผู้ใช้ยืนยัน LAN ของรุ่นก่อนหน้า; รุ่น 0.4.0 ยังต้องตรวจซ้ำ |
| Quick Tunnel | มือถืออีกเครือข่ายเปิด URL และได้เว็บที่เลือก | Logic/lifecycle tests ผ่าน; live ยังไม่ได้ยืนยัน |
| Named Tunnel | โดเมนเดิมเข้าได้หลัง disconnect/reconnect | ต้องใช้บัญชี/โดเมน/token ของเจ้าของ |
| Hotspot หลุด | ไม่ขึ้นพร้อมแชร์ผิด ๆ และ reconnect ได้หลังเน็ตกลับ | helper lifecycle/retry tests ผ่าน; network จริงยังต้องตรวจ |
| Update สำเร็จ | Launcher ได้ receipt แล้วบันทึก last-good | Protocol/path tests; GUI workflow ยังต้องตรวจ |
| Update ล้มเหลว | ไม่ใช้ตัวเสียเป็น last-good และกลับรุ่นก่อนเมื่อมี | ต้องทดสอบ AppKit launch/terminate จริง |
| Backup/restore | เนื้อหากลับครบ, tampered files ถูกปฏิเสธ, ต้นฉบับไม่ถูกทับ | Automated tests ผ่าน |
| Quit/Stop | เว็บหยุดและ helper ของแอปปิด | helper process lifecycle tests ผ่าน; UI Quit ยังต้องตรวจ |
| Login/reboot | เปิด Launcher แล้วโหลดรุ่นปัจจุบันโดยไม่เปิดซ้ำ | ต้องทดสอบ login session จริง |

เซสชันพัฒนาถูกจำกัดการเปิด listener และดาวน์โหลด GitHub จึงไม่ได้ยืนยันการดาวน์โหลด helper/Cloudflare live, UI และเครือข่ายจริง ไม่ควรนับ unit tests เป็นการรับรอง public availability หรือ uptime ของระบบ
# miniserver
