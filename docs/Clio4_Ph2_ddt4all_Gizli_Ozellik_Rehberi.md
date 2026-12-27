# 2018 Renault Clio IV Ph2 Touch Plus (`x98Ph2`) — `ddt4all` Gizli Özellik & Kodlama Rehberi

**Araç:** 2018 Clio IV Phase 2 (`x98Ph2`) — 1.5 dCi 90 hp (`K9K 628`, Manuel, Manuel Klima `CAMAN`)
**Adaptör:** Vgate iCar Pro 2S (Windows Bluetooth COM portu üzerinden `ELM327 Bluetooth` seçilir)

---

## 0. Bağlantı & Altın Güvenlik Kuralları

1. **Vgate iCar Pro 2S Eşleştirme (Windows):**
   - Bluetooth ayarlarından **Android-Vlink** (veya Vgate'in klasik BT kanalı; şifre genelde `1234`) ile eşleştirin *(not: Windows'ta `ddt4all` BLE kanalını değil klasik SPP/COM portunu kullanır; Aygıt Yöneticisi → Bağlantı Noktaları altında giden COM portunu seçin, hız `38400` veya `115200`)*.
2. **Araç Konumu (Zorlamalı Sürekli Kontak / Servis Modu — Manuel Şanzıman):**
   - El frenini çekin, vitesi **1. vitese** takın, kart yuvada (veya araç içinde) olsun.
   - **Fren ve debriyaja HİÇ BASMADAN** Start/Stop tuşuna **5–7 saniye** basılı tutun (ekranda *"Kartı çıkarın"* yazısı çıkana ve kadrandaki tüm ikaz ışıkları sabit yanana kadar).
   - Bu mod 3 dakikalık uyku zaman aşımını iptal eder; tüm beyinler uyanır ve kodlama ortasında kontak kendiliğinden kapanmaz *(işlem bitince Start tuşuna 2 kez basarak kapatabilirsiniz)*. Akü sağlıklı (`>12.1 V`), far ve klima kapalı olmalıdır.
3. **Büyüteç (Auto-Scan) Kullanımı:**
   - Sol üstten araç olarak **`X98 - CLIO IV Ph2`** seçin veya büyüteç ikonuna basıp modüllerin kendi yazılım sürümünü (`SW`) otomatik eşleştirmesini sağlayın.
4. **En Kritik Kural (`NO DATA` Kontrolü):**
   - Bir ekrana girdiğinizde özellikle **EMM Aydınlatma (`Write_Lighting_CF` — 61 parametreli blok)** ve **MediaNav (`ECU Config` — 15 parametreli blok)** ekranlarında sağ taraftaki mevcut değerlerin **tamamının okunmuş olduğundan** (hiçbir kutuda kırmızı `NO DATA` yazmadığından) emin olun ve **önce ekran görüntüsü alın**.
   - Uzman modunu (**Einstein ikonu**) yalnızca yazacağınız an açıp, ilgili satırın yanındaki butona bastıktan sonra kapatın.

---

## 1. EMM — Viraj Aydınlatma, DRL + Arka Stop, Karşılama (`Adres 27`)
**Dosya:** `EMM_EDISON_DDT2000_SW15_V1_1_20151020T111203.json` *(veya otomatik taramada çıkan SW14/SW15)*

### A) Sis Farları ile Viraj Aydınlatma (Cornering Lights)
*(Tek parametreli güvenli yazma — `3B0780`)*
1. Sol ağaçtan: **`EMM_Cornering` → `EMM_Cornering - Configuration`**
2. **`Nbx_Cornering_CF`** değerini `0` → **`1`** yapın.
3. Einstein modunu açıp hemen karşısındaki **`Send`** (`Write_Cornering_CF`) butonuna basın.
4. *(İsteğe bağlı ince ayar — alt tablodaki `Write_Cornering_TP`)*:
   - `Cxx_CorneringSpeed_CF`: Viraj farının çalışacağı üst hız sınırı (varsayılan genelde `40 km/h`).
   - `Cxx_A1_angle_CF` / `Cxx_A2_angle_CF`: Direksiyon açılma/kapanma açısı (`°`).

### B) Gündüz Farı (DRL) ile Arka Stopların Yanması, Sinyalde DRL Kısılması, Karşılama
> **DİKKAT:** Bu ekrandaki **`Send` (`Write_Lighting_CF`)** butonu **61 parametreyi tek blokta** yazar! Ekrana girince tüm kutuların okunduğundan (`NO DATA` olmadığından) %100 emin olun ve mutlaka ekran görüntüsü alın!

1. Sol ağaçtan: **`EMM_Lighting` → `EMM_Lighting - Configuration`** (aşağı kaydırıp tekil bayrakların olduğu alt bölüme inin).
2. İstediğiniz parametreleri değiştirin:
   - **Gündüz farlarıyla arka stoplar da yansın (İskandinav / Megane 4 stili):** `Nbx_rear_tail_with_DRL_CF` = **`1`**
   - **Sinyal verdiğiniz tarafın gündüz farı sönsün/kısılsın:** `Nbx_DRL_closedto_ID_CF` = **`1`**
   - **Follow-Me-Home (Selektörle refakatçi aydınlatma):** `Nbx_FOLLOW_ME_HOME_CF` = **`1`**
   - **Karttan kilitleme/açmada Karşılama & Uğurlama ışık şovu:** `Nbx_Welcome_Goodbye_CF` = **`1`** ve `Nbx_Remote_lighting_CF` = **`1`**
3. Alt bölümün karşısındaki **`Send`** (`Write_Lighting_CF`) butonuna **1 kez** basın.

---

## 2. Gösterge Paneli (Tableau de bord / Cluster — `Adres 51`)
**Dosya:** `Cluster_X98_..._xHAph2_v7.8_20180403T170305.json` *(veya taramada çıkan sürüm)*
*(Her parametrenin kendi bağımsız tekli yazma butonu vardır — çok güvenlidir.)*

### A) Göstergede Saat, Dış Sıcaklık, Kadran Aydınlatması & Vites İpucu
1. Sol ağaçtan: **`Ecran Configuration TdB` → `Config Generale 2`**
2. Önce üstteki **`Lecture Configuration Générale`** butonuna basıp mevcut ayarları okuyun.
3. İstediğiniz satırı seçip **sadece o satırın kendi butonuna** basın:
   - **Göstergede Saat:** `Clock_Displayed` → **`1: Clock displayed`** seç → sağındaki **`Horloge`** butonuna bas.
   - **Göstergede Dış Sıcaklık:** `External_Temperature_Present` → **`3: External Temp. Measurement and Display`** seç → **`Temp. ext.`** butonuna bas.
   - **Gündüz Sürekli Beyaz Kadran Aydınlatması:** `Day_Backlights_Present` → **`1: With`** seç → **`Rhéostat jour`** butonuna bas.
   - **Vites Değiştirme Göstergesi:** `Freeshift_Management_Present` → `1` veya `2` seç → **`Free Shift`** butonuna bas.
   - **Ekonometer:** `Econometer_On_Off` → `1: Activated` seç → **`Ambiance`** butonuna bas.
4. **ZORUNLU SON ADIM:** Üstteki **`Prise en compte des configurations`** butonuna basın *(Gösterge paneli 2 saniyeliğine kapanıp yeniden başlayacak — `SWReset 1103`; ayarlar bu resetle aktif olur).*

### B) Emniyet Kemeri İkaz Sesi veya 120 km/h Hız Uyarısı
1. Sol ağaçtan: **`Ecran Configuration TdB` → `Config Generale 1`**
   - Kemer sesi: `Front_Sbr_Inhibition` → **`SBR Avant`** butonu
   - Aşırı hız uyarısı: `Overspeed_Warning_Present` → **`Survitesse`** butonu
2. Ardından yine **`Prise en compte des configurations`** ile reset atın.

### C) Bakım Aralığı (KM / Gün) ve Yol Bilgisayarı Tüketim Kalibrasyonu
- **Bakım Aralığı (ör. 20.000 km yerine 10.000 veya 15.000 km yapmak):**
  `Ecran Configuration TdB` → **`Config Vidange et Révision (NPE)`** → `Oil_Change_Usual_Distance_In_Km` ve `ServiceUsualDistanceInKM` → karşısındaki **`Dist courante`** butonları → **`Prise en compte des configurations`**.
- **Yol Bilgisayarı Tüketim Sapması Kalibrasyonu:**
  `Configuration jaugeage` → **`Capacité alerte, correction ADAC`** → `C_Adac_Correction` (`0.9`–`1.1` arası çarpan) → **`Ecriture configuration`** → **`Prise en compte des configurations`**.

---

## 3. BCM / UCH — Silecek, Sinyal, Kilit & Korna (`Adres 26`)
**Dosya:** `T4_VS_BCM_BIS_DDT2000_SW14_0_V2_20180705T144314.json` *(veya taramada çıkan SW13/14/15)*
*(Aşağıdakilerin tamamı tek parametreli bağımsız yazmalardır.)*

| Özellik | Sol Ağaç / Ekran | Parametre | Değer | Basılacak Buton |
| :--- | :--- | :--- | :--- | :--- |
| **Geri Viteste Arka Sileceğin Otomatik Çalışmasını Kapatma/Açma** | `Rear Wiper` → `Rear Wiper - Configuration` | `LINKED_WITH_REVERSE_CF` | `false` (kapatır) / `true` (açar) | Satır sonundaki **`Send`** |
| **Tek Dokunuş Otoban Sinyali (3x Sinyal)** | `Flashers` → `Flashers - Configuration` | `T_PULSE_CF` | `true` | Satır sonundaki **`Send`** |
| **Ani Frende Dörtlü Flaşör Yanması** | `Flashers` → `Flashers - Configuration` | `HAZARD_WITH_BRAKE_CF` | `true` | Satır sonundaki **`Send`** |
| **Hareket Halinde Kapı Kilitleme Hız Eşiği** | `Doorlock` → `Doorlock - Configuration` | `LWS_SPEED_THRESH_CF` | ör. `7` veya `10` (`km/h`) | Satır sonundaki **`Send`** |
| **Kilitlemede Korna Sesi (Bip-Bip)** *(destekleyen BCM'lerde)* | `Alarm Perimetric` → `Alarm Perimetric - Configuration` | `BIPBIP_LOCK_CF` | `true` / `false` | Satır sonundaki **`Send`** |

---

## 4. MediaNav Evolution — Kamera, Park Ekranı, Tema (`Adres 13`)
**Dosya:** `ULC_gen3_v4.0_20170912T094509.json` *(Linux yeni nesilse `ULC_gen4_v1.3`)*

> **ÖNEMLİ:** MediaNav multimedya CAN (`CAN2` — OBD pin 12 & 13) hattında olabilir! Standart OBD pinlerinden (`6 & 14`) doğrudan yanıt verirse (`712/732` üzerinden MediaNav voltaj sensörünüz çalıştıysa aracınızda BIC/ağ geçidi üzerinden doğrudan erişim var demektir!) kablo aparatına gerek kalmadan kodlanır. **Asla `WRITE ALL` butonuna basmayın**, sadece değiştirdiğiniz grubun butonuna basın:

1. Sol ağaçtan: **`1 - Configuration` → `12 - ECU configuration`**
   - **Açılış Logosu / Tema (`Renault` / `Renault GT` / `Renault RS`):** `Car maker` seç → **`write car maker`** butonuna bas.
   - **Renk Şeması (Mavi/Koyu Renault vs Dacia):** `UI Config.Colouring` seç → *(aynı gruptaki diğer `UI Config.*` kutularının okunmuş olduğundan emin ol!)* → **`write UI config`** butonuna bas.
   - **Geri Görüş Kamerası (Kamera takıldığında):** `ECU Config.Rear View Camera` = `Fitted` → *(diğer `ECU Config.*` kutularının okunmuş olduğundan emin ol!)* → **`write ECU config`** butonuna bas.
   - **Park Sensörü Görsel Ekranı:** `UPA.HMI` = `UPA rear` → **`write UPA`** butonuna bas.
   - **Hıza Duyarlı Ses Artışı:** `RadioSDVCcurve` = `Speed 1..5` → **`write SDVC`** butonuna bas.
2. Değişikliklerin geçerli olması için: **`1 - Configuration` → `11 - ECU reset` → `Reset Hard`** butonuna basın (MediaNav yeniden başlar).
