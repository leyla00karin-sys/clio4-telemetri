// ============================================================================
// Clio 4 — LILYGO T-Display-S3 (Lehimli Pinli Versiyon) Parametrik 3D Kasa
// OpenSCAD Kaynak Dosyası (İsterseniz ölçüleri milimetrik değiştirebilirsiniz)
// ============================================================================

$fn = 32;

// 1. Kart & Baskı Tolerans Parametreleri (mm)
pcb_l        = 62.0;  // LilyGO T-Display-S3 PCB uzunluğu
pcb_w        = 26.0;  // LilyGO T-Display-S3 PCB genişliği
tol          = 0.4;   // FDM ABS/ASA kenar toleransı
wall         = 2.2;   // Dış duvar kalınlığı
front_t      = 1.8;   // Ön çerçeve kalınlığı
inner_depth  = 14.2;  // 2.6mm ekran + 1.6mm PCB + 10.0mm arka lehimli pin boşluğu!
lip_depth    = 2.0;   // Arka kapak geçme derinliği
lid_thick    = 2.0;   // Arka kapak et kalınlığı

in_l   = pcb_l + tol * 2;
in_w   = pcb_w + tol * 2;
body_h = front_t + inner_depth + lip_depth;

// Hangi parçayı görmek/dışa aktarmak isterseniz seçin:
// "all", "front", "lid_flat", "buttons"
PART = "all";

module front_case() {
    difference() {
        translate([-wall, -wall, 0])
            cube([in_l + wall*2, in_w + wall*2, body_h]);

        // İç kart + lehimli pin boşluğu
        translate([0, 0, front_t])
            cube([in_l, in_w, body_h]);

        // 1.9" IPS Aktif Ekran Penceresi (43.2 x 23.2 mm)
        translate([10.6, 1.8, -0.5])
            cube([43.2, 23.2, front_t + 1]);

        // Ön Yüz Boot (GPIO0) ve IO14 Buton Delikleri
        translate([1.9, 3.4, -0.5])  cube([5.2, 5.2, front_t + 1]);
        translate([1.9, 18.2, -0.5]) cube([5.2, 5.2, front_t + 1]);

        // Sol Yan USB-C U-Kanalı (90° L-kablo uyumlu, desteksiz)
        translate([-wall - 0.5, 7.1, 3.2])
            cube([wall + 1, 12.6, body_h]);

        // Yan Reset Tuşu Çentiği
        translate([6.2, -wall - 0.5, 4.0])
            cube([4.0, wall + 1, body_h]);
    }
}

module flat_back_lid() {
    fit = 0.25;
    lip_h = lid_thick + 2.4;
    post_h = lid_thick + 9.8;

    difference() {
        union() {
            // Dış kapak plakası
            translate([-wall, -wall, 0])
                cube([in_l + wall*2, in_w + wall*2, lid_thick]);

            // Geçme çerçevesi
            difference() {
                translate([fit, fit, lid_thick])
                    cube([in_l - fit*2, in_w - fit*2, 2.4]);
                translate([fit + 1.8, fit + 1.8, lid_thick - 0.1])
                    cube([in_l - fit*2 - 3.6, in_w - fit*2 - 3.6, 2.6]);
            }

            // USB-C ve Reset kapak kulakçıkları
            translate([-wall, 7.3, lid_thick]) cube([wall + fit, 12.2, 7.4]);
            translate([6.4, -wall, lid_thick]) cube([3.6, wall + fit, 8.8]);

            // Pinlere değmeyen 4 köşe PCB sabitleme ayağı
            translate([57.5, 3.0, lid_thick])  cube([3.0, 3.5, post_h - lid_thick]);
            translate([57.5, 20.3, lid_thick]) cube([3.0, 3.5, post_h - lid_thick]);
            translate([1.5, 2.5, lid_thick])   cube([3.0, 3.0, post_h - lid_thick]);
            translate([1.5, 21.3, lid_thick])  cube([3.0, 3.0, post_h - lid_thick]);
        }

        // Havalandırma yarıkları
        for (i = [0:4]) {
            translate([16.0 + i*7.0, 7.0, -0.5])
                cube([2.4, 12.8, lid_thick + 1]);
        }
    }
}

module button_caps() {
    for (ox = [0, 10]) {
        translate([ox, 0, 0]) {
            cube([6.8, 6.8, 1.0]);
            translate([1.1, 1.1, 1.0]) cube([4.6, 4.6, 2.4]);
        }
    }
}

if (PART == "front")    front_case();
if (PART == "lid_flat") flat_back_lid();
if (PART == "buttons")  button_caps();
if (PART == "all") {
    front_case();
    translate([0, 40, 0]) flat_back_lid();
    translate([75, 0, 0]) button_caps();
}
