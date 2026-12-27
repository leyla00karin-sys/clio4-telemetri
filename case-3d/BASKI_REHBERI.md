# Clio 4 — LILYGO T-Display-S3 (Lehimli Pinli) 3D Kasa Baskı Rehberi

Bu klasördeki `.stl` dosyaları, Robotistan’dan alınan **lehimli pin ayaklı (header pinli) LILYGO T-Display-S3** kartı için sıfır destekle (support-free) 3D yazdırılmak üzere özel olarak tasarlanmıştır.

## Hangi Dosyaları 3D Baskı Sitesine Yüklemelisiniz?

Online 3D baskı sitesine (`ucuz3d.com`, `3dbasici.com`, `3dprin.tr`, `3dhane.net` vb.) şu **3 dosyayı** yüklemeniz yeterlidir:

1. **`01_on_govde_kasa.stl`** *(Zorunlu)* — Ana ön gövde (`67.2 × 31.2 × 18.0 mm`). Arka kısımda lehimli pinler için **10 mm yalıtımlı boşluk** vardır.
2. **Arka Kapak (İkisinden birini seçin):**
   - **`02b_arka_kapak_15derece_clio4.stl`** *(Önerilen — MediaNav altına / konsol üstüne yapıştırınca ekranı sürücüye doğru 15° yukarı çevirir, alt yüzeyi 3M VHB bant için düzdür).*
   - **`02a_arka_kapak_duz.stl`** *(Eğer düz dikey bir yüzeye veya mıknatısla yapıştıracaksanız bunu seçin).*
3. **`03_tus_kapaklari_2adet.stl`** *(Opsiyonel ama şık)* — `Boot` ve `IO14` tuşları için içten oturan 2 adet tuş kapağı.

---

## Baskı Ayarları (Sipariş Notuna Yazılacaklar)

| Ayar | Önerilen Değer | Neden? |
| :--- | :--- | :--- |
| **Malzeme** | **Siyah ASA** veya **Siyah ABS** | **ÖNEMLİ:** PLA araç içinde yaz sıcağında (60°C+) yamulur/erir. ASA veya ABS 100°C'ye kadar dayanır. |
| **Katman Kalınlığı** | **0.20 mm** | Pürüzsüz dış yüzey ve doğru geçme toleransı için ideal. |
| **Doluluk (Infill)** | **%25 – %30** | Hafif ama sağlam gövde. |
| **Destek (Support)** | **Gerekmiyor (Kapalı)** | Tüm parçalar tablaya düz oturacak şekilde desteksiz tasarlandı. |

---

## Montaj Sırası (30 Saniye, Sıfır Vida)

1. `03_tus_kapaklari_2adet.stl` parçalarını ön gövdenin içinden 2 küçük kare deliğe bırakın (geniş kenarları sayesinde dışarı düşmezler).
2. LILYGO T-Display-S3 kartını **ekranı ön pencereye, USB-C ucu soldaki geniş kanala** gelecek şekilde dikkatlice oturtun.
3. Seçtiğiniz arka kapağı (düz veya 15° standlı) arkadan bastırıp kapatın; içteki 4 güvenli ayak pin sıralarına hiç dokunmadan kartı sabitler.
4. Alt tabana **3M VHB bant** yapıştırıp Clio 4 konsoluna sabitleyin ve **90° L-uçlu USB-C** kablonuzu takın.
