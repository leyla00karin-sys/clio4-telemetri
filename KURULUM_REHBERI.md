# Clio4 Telemetri — iPhone Kurulum ve Kullanım Rehberi

Bu proje, **2018 Renault Clio IV Phase 2 (`x98Ph2`) 1.5 dCi 90 hp (`K9K 628`)** aracınızdaki 11 ECU modülünden **181 doğrulanmış sensörü** (137 çekirdek/özel sensör + 44 resmi PyREN CLIP sensörü, 490 Türkçe CLIP DTC + 1.065 alt tip ve 11-ECU UDS `22F1xx` / DiagOnCAN `2180`/`2181` kimlik okuma) **Vgate iCar Pro 2S (`IOS-Vlink` BLE)** üzerinden anlık okuyup analiz etmek için hazırlanmış **salt-okunur** yerel iOS (SwiftUI) uygulamasıdır.

> **Güvenlik Garantisi:** Uygulama içinde `ELM327Session` seviyesinde katı salt-okunur filtre vardır. Yalnızca `AT` ve okuma servisleri (`01, 03, 07, 0A, 19, 21, 22`) çalışır; beyin yazma veya arıza silme komutları (`04, 14, 2E, 3B, 27, 11`) kod düzeyinde engellenmiştir.

---

## Yöntem 1: Mac Olmadan Windows'tan `.ipa` Oluşturup iPhone'a Kurma (Önerilen)

Klasörde hazır `.github/workflows/build-ipa.yml` dosyası bulunduğu için ücretsiz bir **GitHub** hesabıyla bulutta otomatik `.ipa` derleyebilirsiniz:

1. GitHub'da **Private (Gizli)** yeni bir repo oluşturun (ör. `clio4-telemetri-ios`).
2. `ClioTelemetryApp` klasörünün içeriğini bu repoya yükleyin (`git push` veya GitHub web arayüzünden yükleme).
3. GitHub'da **Actions** sekmesine girin → **"Build Unsigned iOS IPA"** iş akışı otomatik çalışacaktır (yaklaşık 3–4 dakika sürer; birim testlerini de çalıştırır).
4. İşlem yeşil tik ile bitince sayfanın altındaki **Artifacts** bölümünden **`ClioTelemetry-iOS-IPA`** dosyasını indirin ve ZIP içinden `ClioTelemetry.ipa` dosyasını çıkarın.

### iPhone'a Yükleme (Sideloadly veya SideStore)
- **Seçenek A — SideStore (En Rahat, 7 Günde Bir Bilgisayarsız Yenileme):**
  1. İlk kurulumu Windows'tan SideStore rehberiyle yapıp iPhone'a SideStore kurun.
  2. `ClioTelemetry.ipa` dosyasını iPhone'da SideStore ile açıp kurun.
  3. WireGuard/StosVPN açıkken haftada bir tek dokunuşla (bilgisayarsız) uygulamayı yenileyebilirsiniz.
- **Seçenek B — Sideloadly (Windows'tan Kablo ile):**
  1. Windows'a **Sideloadly** kurun, iPhone'u USB ile bağlayın.
  2. `ClioTelemetry.ipa` dosyasını sürükleyip kendi Apple ID'nizle imzalayarak yükleyin.
- **İlk Açılış İzni:** iPhone'da `Ayarlar → Genel → VPN ve Aygıt Yönetimi` altından Apple ID profilinize **Güven** deyin.

---

## Yöntem 2: Mac ve Xcode ile Doğrudan Kurulum

Mac bilgisayarınız varsa terminalde `ClioTelemetryApp` klasörüne girip şu komutları çalıştırın:

```bash
brew install xcodegen
xcodegen generate
open ClioTelemetry.xcodeproj
```

Xcode açıldığında **Signing & Capabilities** sekmesinden kendi Apple ID'nizi (Personal Team) seçin, iPhone'unuzu bağlayıp **Run (⌘R)** tuşuna basın.

---

## Araçta İlk Bağlantı (Vgate iCar Pro 2S)

1. Vgate iCar Pro 2S adaptörünü aracın OBD-II soketine takın ve kontağı açın (veya motoru çalıştırın).
2. **Önemli:** iPhone'un `Ayarlar → Bluetooth` ekranından cihazı **eşleştirmeyin** (iOS'ta BLE cihazları doğrudan uygulamanın içinden bağlanır).
3. **Clio4 Telemetri** uygulamasını açın → Sol üstteki bağlantı hapına dokunun → **BLE Adaptör Tara** deyin → Listede çıkan **`IOS-Vlink`** (veya `Vgate`) cihazına dokunun.
4. Araç dışındayken tüm ekranları test etmek isterseniz bağlantı menüsünden **Demo / Simülasyon Modu**nu (Normal Sürüş, Aktif DPF Rejeni, Park & Akü, Uyarı & Ekspertiz) başlatabilirsiniz.
