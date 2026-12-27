# Clio IV 1.5 dCi (K9K 628 · EDC17C84) — DPF Servis Rejenerasyonu (`SC017`) Kullanım Kılavuzu

Bu kılavuz, **Clio4 Telemetri** uygulamasındaki resmi Renault CLIP `SC017` Statik Partikül Filtresi (DPF) Servis Rejenerasyonu Sihirbazının güvenli ve doğru kullanımı için hazırlanmıştır.

---

## 1. Ne Zaman Kullanılmalı?
- **Normal Durumlarda (`< 18–20 g`):** Bu özelliği kullanmanıza **gerek yoktur**. Aracı çevre yolunda 2000–2500 RPM bandında 15–20 dakika sabit sürerek doğal yoldan temizletmek her zaman ilk tercihtir.
- **Ne Zaman Kullanılır?** Sürekli kısa mesafe / yoğun trafik nedeniyle doğal rejenerasyon defalarca yarıda kalmışsa, kurum yükü yükselmişse ve yola çıkma imkanı olmadan sabit yerde güvenli temizlik yapılması gerekiyorsa kullanılır.
- **Güvenli Sınır:** ECU yalnızca **`1.0 g – 46.1 g`** aralığında servis rejenerasyonuna izin verir (`< 1.0 g` ise filtre zaten temizdir; `> 46.1 g` ise aşırı kurum/ısı riski nedeniyle ECU işlemi kilitler).

---

## 2. Başlamadan Önce Araç Hazırlığı (5 Zorunlu Adım)
1. **Açık Hava ve Güvenli Zemin:** Aracı mutlaka **açık havaya** ve **beton veya asfalt** zemine park edin. Kapalı garajda, kuru ot/yaprak veya yağlı zemin üzerinde **kesinlikle çalıştırmayın**. Egzoz çıkışının en az 1.5–2 metre arkasında hiçbir nesne bulunmasın.
2. **Yağ Seviyesi ve Yakıt Kontrolü:**
   - Düz zeminde motor yağ çubuğunu kontrol edin: Seviye **Min ile Max arasında** olmalıdır (`Max` çizgisini aşmışsa yağa fazla mazot karışmış demektir; önce yağ değişimi yapılmalıdır).
   - Depoda en az **çeyrek depo (~10+ litre)** mazot bulunmalıdır.
3. **Vites, El Freni ve Kaput:** Vitesi **Boşa (`N`)** alın, **el frenini sıkıca çekin**. Motor bölmesinin rahat hava alması için kaputu açık bırakabilirsiniz.
4. **Elektrik Tüketicileri:** Klimayı (`A/C`), farları, cam/koltuk ısıtıcıları ve radyoyu kapatın.
5. **Motor ve Telefon Hazırlığı:**
   - Motoru çalıştırın (motor suyunun biraz ısınmış olması toplam süreyi kısaltır).
   - Telefon şarjının **%40 üzerinde** olduğundan (veya şarja takılı olduğundan) ve Düşük Güç Modunda olmadığından emin olun.

---

## 3. Uygulamadan Adım Adım Başlatma

### Adım 0 — Adaptör Bağlantısı
1. **Vgate iCar Pro 2S (`IOS-Vlink`)** adaptörünü OBD-II portuna takın.
2. Uygulamayı açıp **"Adaptöre Bağlan"** butonuna dokunun; üst barda yeşil bağlantı noktasını ve Kokpit'te canlı motor devrini (`RPM`) görün.

### Adım 1 — Sihirbazı Açma ve Güvenlik Onayı
1. Alt sekmeden **Analiz** ekranına geçin ve üstteki sekmeden **DPF** bölümünü seçin.
2. Aşağıdaki **"DPF SERVİS REJENERASYONU (CLIP SC017)"** kartında yer alan turuncu **"DPF Servis Rejenerasyonu Sihirbazını Aç"** butonuna dokunun.
3. Ekrandaki **3 güvenlik onay kutusunu** kontrol edip işaretleyin ve **"Güvenlik Şartlarını Onayla ve İlerle"** butonuna basın.

### Adım 2 — Canlı ECU Ön-Koşul Kontrolü (`6/6 Hazır`)
Bu ekranda henüz rejenerasyon başlamaz; uygulama Motor Beyni (`7E0`) üzerinden 6 şartı canlı kontrol eder:
1. `Motor Beyni (EDC17C84) Doğrulaması`
2. `Motor Çalışır Durumda` (`~800 RPM`)
3. `Araç Sabit (0 km/h)`
4. `ECU Rejenerasyon Güvenlik İzni (EVET)`
5. `DPF Kurum Yükü Sınırı (1.0 – 46.1 g)`
6. `Hararet & Yağ Seyrelme Güvenliği`

> **İpucu:** Yalnızca ön-koşulları test etmek istiyorsanız bu aşamada sağ üstteki **"Kapat"** butonuyla hiçbir işlem başlatmadan güvenle çıkabilirsiniz.

- 6 maddenin tamamı yeşil (`6/6 Hazır`) olduğunda alttaki turuncu **"Servis Rejenerasyonunu Başlat (SC017)"** butonuna dokunun ve açılan son onay penceresinde **"Başlat (VP266)"** seçeneğini onaylayın.

---

## 4. İşlem Sırasında Neler Olacak? (~25–35 Dakika)

> **KRİTİK KURAL:** İşlem başladıktan sonra bitene kadar **fren, debriyaj veya gaz pedalına basmayın**, aracı hareket ettirmeyin, OBD adaptörünü sökmeyin ve uygulamayı ekranda açık tutun (uygulama ekran kilidini otomatik kapatır).

1. **Isınma Fazı:** Motor devri otomatik olarak **~2500 RPM** seviyesine yükselir. Motor sesinin değişmesi normaldir. Egzoz ve türbin sıcaklıkları kademeli olarak yükselir.
   - *Eğer ekranda sarı "CLIP Isınma İpucu" görünür ve ısınma yavaş kalırsa:* Klimayı (`A/C`) açmadan kabin fanını son hıza ve uzun farları açarak alternatör yükünü destekleyebilirsiniz.
2. **Temizleme Fazı:** DPF giriş sıcaklığı **~580–630°C** bandına ulaşır ve filtre içindeki kurum yakılır. Egzozdan koku veya hafif duman gelmesi normaldir. Ekrandan **Kalan Kurum (g)** düşüşünü ve **% İlerleme** çubuğunu canlı izleyebilirsiniz.
3. **Soğutma Fazı:** Temizlik tamamlandığında ECU motor devrini kademeli düşürerek egzoz hattını güvenli sıcaklığa soğutur. **Bu aşamada motoru stop etmeyin; soğutma fazının kendiliğinden bitmesini bekleyin.**
4. **Tamamlanma:** Ekranda yeşil **"DPF REJENERASYONU BAŞARILI"** kartı görünür ve motor normal rölantiye (~800 RPM) döner. **"Sihirbazı Kapat ve Normal Telemetriye Dön"** butonuna dokunun; motoru stop etmeden önce rölantide 1–2 dakika daha çalıştırın.

---

## 5. Acil Durumda Durdurma (2 Yöntem)
1. **Uygulama Üzerinden (Önerilen):** Ekranın altındaki kırmızı **"ACİL DURDUR (VP267)"** butonuna dokunup **"Hemen Durdur"** onayını verin. Motor rölantiye düştükten sonra egzozun soğuması için motoru hemen kapatmayıp 1–2 dakika rölantide bekletin.
2. **Fiziksel Yedek (Telefon kapanırsa veya bağlantı koparsa):** Aracın **START/STOP marş butonuna 3 saniye içinde 2 kez kısa basın** (motor durur). Resmi Renault servis prosedürü gereği kontağı tekrar açmadan önce **en az 9 dakika bekleyin**.

---

## 6. İşlem Sonrası Kontrol
- Durduğu yerde yapılan servis rejenerasyonu yoğun post-enjeksiyon kullandığı için işlem sonrasında **Analiz → DPF → Yağ Seyrelme (%)** değerini ve ertesi gün düz zeminde motor yağ çubuğunu kontrol edin. Yağ bakım zamanınız yaklaştıysa yağ ve filtre değişimi yapılması önerilir.
