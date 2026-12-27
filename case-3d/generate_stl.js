#!/usr/bin/env node
/**
 * Clio 4 — LilyGO T-Display-S3 (Lehimli Pinli Versiyon) 3D Kasa STL Üretici
 * -------------------------------------------------------------------------
 * Tamamen su geçirmez (watertight 2-manifold) ikili .STL dosyaları üretir.
 * Desteksiz (0 support) FDM 3D baskıya (ASA / ABS) göre tasarlanmıştır.
 *
 * Kart Ölçüleri (Xinyuan-LilyGO Resmi Teknik Çizim):
 *   PCB: 62.0 x 26.0 x 1.6 mm
 *   Ekran cam/modül yüksekliği: ~2.6 mm
 *   Arka lehimli 2.54mm erkek pin başlıkları: ~8.5 mm (10.0 mm boşluk bırakıldı)
 *   Aktif 1.9" IPS ekran: 42.72 x 22.7 mm (USB-C kenarından X = 10.6..53.8 mm)
 *   Ön butonlar: Boot (GPIO0) & IO14 (USB-C kenarından X ≈ 4.5 mm, Y ≈ 6.0 & 20.8 mm)
 *   Yan Reset butonu: X ≈ 8.0 mm, Y = 0 kenarında
 */

const fs = require('fs');
const path = require('path');

const OUT_DIR = __dirname;

// ============================================================================
// Non-uniform 3D Grid CSG Motoru (Sıfır T-junction, %100 Watertight Manifold)
// ============================================================================
class GridSolid {
  constructor() {
    this.ops = [];
  }

  addBox(x0, x1, y0, y1, z0, z1) {
    this.ops.push({ type: 'add', x0, x1, y0, y1, z0, z1 });
    return this;
  }

  subBox(x0, x1, y0, y1, z0, z1) {
    this.ops.push({ type: 'sub', x0, x1, y0, y1, z0, z1 });
    return this;
  }

  // Belirli bir eğimli taban / destek yüzeyi eklemek için özel dönüşüm
  buildMesh(vertexTransform = null) {
    const xsSet = new Set();
    const ysSet = new Set();
    const zsSet = new Set();

    const round6 = (v) => Math.round(v * 1e6) / 1e6;

    for (const op of this.ops) {
      xsSet.add(round6(op.x0)); xsSet.add(round6(op.x1));
      ysSet.add(round6(op.y0)); ysSet.add(round6(op.y1));
      zsSet.add(round6(op.z0)); zsSet.add(round6(op.z1));
    }

    const xs = Array.from(xsSet).sort((a, b) => a - b);
    const ys = Array.from(ysSet).sort((a, b) => a - b);
    const zs = Array.from(zsSet).sort((a, b) => a - b);

    const nx = xs.length - 1;
    const ny = ys.length - 1;
    const nz = zs.length - 1;

    const filled = new Uint8Array(nx * ny * nz);
    const idx = (ix, iy, iz) => (ix * ny + iy) * nz + iz;

    for (let ix = 0; ix < nx; ix++) {
      const cx = (xs[ix] + xs[ix + 1]) * 0.5;
      for (let iy = 0; iy < ny; iy++) {
        const cy = (ys[iy] + ys[iy + 1]) * 0.5;
        for (let iz = 0; iz < nz; iz++) {
          const cz = (zs[iz] + zs[iz + 1]) * 0.5;
          let state = 0;
          for (const op of this.ops) {
            if (cx > op.x0 && cx < op.x1 && cy > op.y0 && cy < op.y1 && cz > op.z0 && cz < op.z1) {
              state = op.type === 'add' ? 1 : 0;
            }
          }
          filled[idx(ix, iy, iz)] = state;
        }
      }
    }

    const isFilled = (ix, iy, iz) => {
      if (ix < 0 || ix >= nx || iy < 0 || iy >= ny || iz < 0 || iz >= nz) return 0;
      return filled[idx(ix, iy, iz)];
    };

    const pt = (x, y, z) => (vertexTransform ? vertexTransform(x, y, z) : [x, y, z]);
    const tris = [];

    const emitQuad = (p0, p1, p2, p3) => {
      tris.push([p0, p1, p2]);
      tris.push([p0, p2, p3]);
    };

    for (let ix = 0; ix < nx; ix++) {
      const x0 = xs[ix], x1 = xs[ix + 1];
      for (let iy = 0; iy < ny; iy++) {
        const y0 = ys[iy], y1 = ys[iy + 1];
        for (let iz = 0; iz < nz; iz++) {
          if (!isFilled(ix, iy, iz)) continue;
          const z0 = zs[iz], z1 = zs[iz + 1];

          // -X yüzeyi (dış normal -X)
          if (!isFilled(ix - 1, iy, iz)) {
            emitQuad(pt(x0, y0, z0), pt(x0, y0, z1), pt(x0, y1, z1), pt(x0, y1, z0));
          }
          // +X yüzeyi (dış normal +X)
          if (!isFilled(ix + 1, iy, iz)) {
            emitQuad(pt(x1, y0, z0), pt(x1, y1, z0), pt(x1, y1, z1), pt(x1, y0, z1));
          }
          // -Y yüzeyi (dış normal -Y)
          if (!isFilled(ix, iy - 1, iz)) {
            emitQuad(pt(x0, y0, z0), pt(x1, y0, z0), pt(x1, y0, z1), pt(x0, y0, z1));
          }
          // +Y yüzeyi (dış normal +Y)
          if (!isFilled(ix, iy + 1, iz)) {
            emitQuad(pt(x0, y1, z0), pt(x0, y1, z1), pt(x1, y1, z1), pt(x1, y1, z0));
          }
          // -Z yüzeyi (dış normal -Z)
          if (!isFilled(ix, iy, iz - 1)) {
            emitQuad(pt(x0, y0, z0), pt(x0, y1, z0), pt(x1, y1, z0), pt(x1, y0, z0));
          }
          // +Z yüzeyi (dış normal +Z)
          if (!isFilled(ix, iy, iz + 1)) {
            emitQuad(pt(x0, y0, z1), pt(x1, y0, z1), pt(x1, y1, z1), pt(x0, y1, z1));
          }
        }
      }
    }

    return tris;
  }
}

// İki ayrı ayrık mesh'i birleştirir (ör. 2 adet tuş kapağı aynı tablada)
function mergeMeshes(...meshes) {
  return meshes.flat();
}

// Mesh'i Z=0 tabanına ve X>=0, Y>=0 pozitif bölgeye taşır (Slicer dostu)
function normalizeToBed(tris) {
  let minX = Infinity, minY = Infinity, minZ = Infinity;
  for (const t of tris) {
    for (const p of t) {
      if (p[0] < minX) minX = p[0];
      if (p[1] < minY) minY = p[1];
      if (p[2] < minZ) minZ = p[2];
    }
  }
  return tris.map((t) => t.map((p) => [p[0] - minX, p[1] - minY, p[2] - minZ]));
}

// Binary STL yazıcı + sıkı 2-manifold su geçirmezlik & hacim doğrulayıcısı
function writeAndVerifySTL(filename, tris) {
  const normalized = normalizeToBed(tris);

  // 1) Manifold ve Hacim Kontrolü
  const edgeMap = new Map();
  const keyOf = (p) => `${p[0].toFixed(4)},${p[1].toFixed(4)},${p[2].toFixed(4)}`;
  let signedVolume = 0;
  let minX = Infinity, maxX = -Infinity;
  let minY = Infinity, maxY = -Infinity;
  let minZ = Infinity, maxZ = -Infinity;

  for (const [a, b, c] of normalized) {
    for (const p of [a, b, c]) {
      minX = Math.min(minX, p[0]); maxX = Math.max(maxX, p[0]);
      minY = Math.min(minY, p[1]); maxY = Math.max(maxY, p[1]);
      minZ = Math.min(minZ, p[2]); maxZ = Math.max(maxZ, p[2]);
    }
    // Signed tetrahedron volume
    const v321 = c[0] * b[1] * a[2];
    const v231 = b[0] * c[1] * a[2];
    const v312 = c[0] * a[1] * b[2];
    const v132 = a[0] * c[1] * b[2];
    const v213 = b[0] * a[1] * c[2];
    const v123 = a[0] * b[1] * c[2];
    signedVolume += (1.0 / 6.0) * (-v321 + v231 + v312 - v132 - v213 + v123);

    const edges = [[a, b], [b, c], [c, a]];
    for (const [u, v] of edges) {
      const ku = keyOf(u), kv = keyOf(v);
      const dirKey = `${ku}->${kv}`;
      edgeMap.set(dirKey, (edgeMap.get(dirKey) || 0) + 1);
    }
  }

  let openEdges = 0;
  for (const [dirKey, count] of edgeMap.entries()) {
    const [ku, kv] = dirKey.split('->');
    const revCount = edgeMap.get(`${kv}->${ku}`) || 0;
    if (count !== 1 || revCount !== 1) openEdges++;
  }

  if (openEdges > 0 || signedVolume <= 0) {
    throw new Error(`${filename} doğrulama HATASI! openEdges=${openEdges}, volume=${signedVolume.toFixed(2)}`);
  }

  // 2) Binary STL Yaz
  const buf = Buffer.alloc(84 + normalized.length * 50);
  const header = `Clio4 LilyGO T-Display-S3 Case - ${filename}`;
  buf.write(header.slice(0, 79), 0, 'ascii');
  buf.writeUInt32LE(normalized.length, 80);

  let offset = 84;
  for (const [a, b, c] of normalized) {
    const ux = b[0] - a[0], uy = b[1] - a[1], uz = b[2] - a[2];
    const vx = c[0] - a[0], vy = c[1] - a[1], vz = c[2] - a[2];
    let nx = uy * vz - uz * vy;
    let ny = uz * vx - ux * vz;
    let nz = ux * vy - uy * vx;
    const len = Math.hypot(nx, ny, nz) || 1;
    nx /= len; ny /= len; nz /= len;

    buf.writeFloatLE(nx, offset); offset += 4;
    buf.writeFloatLE(ny, offset); offset += 4;
    buf.writeFloatLE(nz, offset); offset += 4;
    for (const p of [a, b, c]) {
      buf.writeFloatLE(p[0], offset); offset += 4;
      buf.writeFloatLE(p[1], offset); offset += 4;
      buf.writeFloatLE(p[2], offset); offset += 4;
    }
    buf.writeUInt16LE(0, offset); offset += 2;
  }

  const outPath = path.join(OUT_DIR, filename);
  fs.writeFileSync(outPath, buf);

  const volCm3 = signedVolume / 1000.0;
  const estGramsASA = volCm3 * 1.07; // ASA yoğunluğu ~1.07 g/cm³
  console.log(
    `[OK] ${filename.padEnd(36)} | ` +
    `${(maxX - minX).toFixed(1)} x ${(maxY - minY).toFixed(1)} x ${(maxZ - minZ).toFixed(1)} mm | ` +
    `Hacim: ${volCm3.toFixed(2)} cm³ (~${estGramsASA.toFixed(1)}g ASA) | ` +
    `Üçgen: ${normalized.length} | Manifold: %100`
  );
}

// ============================================================================
// ORTAK PARAMETRELER (mm)
// ============================================================================
const P = {
  pcbL: 62.0,
  pcbW: 26.0,
  tol: 0.4,          // Her kenarda 0.4 mm FDM ABS/ASA baskı toleransı
  wall: 2.2,         // Yan duvar kalınlığı
  frontT: 1.8,       // Ön çerçeve kalınlığı
  innerDepth: 14.2,  // 2.6mm ekran + 1.6mm PCB + 10.0mm lehimli arka pin boşluğu!
  lipDepth: 2.0,     // Arka kapağın içine geçme payı
  lidThick: 2.0      // Arka kapak arka duvar kalınlığı
};

const inL = P.pcbL + P.tol * 2;           // 62.8 mm
const inW = P.pcbW + P.tol * 2;           // 26.8 mm
const outL = inL + P.wall * 2;            // 67.2 mm (X: -2.2 .. 65.0)
const outW = inW + P.wall * 2;            // 31.2 mm (Y: -2.2 .. 29.0)
const bodyH = P.frontT + P.innerDepth + P.lipDepth; // 18.0 mm (Z: 0 .. 18.0)

// ============================================================================
// PARÇA 1: ÖN GÖVDE KASASI (01_on_govde_kasa.stl)
// Baskı yönü: Ön yüz (Z=0) tablaya yapışık -> SIFIR DESTEK!
// ============================================================================
function buildFrontCase() {
  const g = new GridSolid();

  // Ana dış gövde bloğu
  g.addBox(-P.wall, inL + P.wall, -P.wall, inW + P.wall, 0, bodyH);

  // Dış köşe yumuşatma pahları (estetik 1.0 mm basamaklı pah, desteksiz)
  const ch = 0.8;
  g.subBox(-P.wall, -P.wall + ch, -P.wall, -P.wall + ch, 0, bodyH);
  g.subBox(inL + P.wall - ch, inL + P.wall, -P.wall, -P.wall + ch, 0, bodyH);
  g.subBox(-P.wall, -P.wall + ch, inW + P.wall - ch, inW + P.wall, 0, bodyH);
  g.subBox(inL + P.wall - ch, inL + P.wall, inW + P.wall - ch, inW + P.wall, 0, bodyH);

  // İç kart + lehimli pin boşluğu (Z = 1.8 .. 18.0 mm)
  g.subBox(0, inL, 0, inW, P.frontT, bodyH);

  // 1.9" IPS Aktif Ekran Penceresi (X = 10.6 .. 53.8 mm, Y = 1.8 .. 25.0 mm)
  g.subBox(10.6, 53.8, 1.8, 25.0, 0, P.frontT);

  // Ön Yüz 2 Fiziksel Tuş Deliği (Boot: Y=6.0, IO14: Y=20.8, X=4.5 merkezli, 5.2x5.2mm)
  g.subBox(1.9, 7.1, 3.4, 8.6, 0, P.frontT);
  g.subBox(1.9, 7.1, 18.2, 23.4, 0, P.frontT);

  // Sol Yan Duvar USB-C Yuvası (U-kanal: Z = 3.2 .. 18.0 -> desteksiz baskı!)
  // Kalın 90° L-tipi USB-C fiş kafası rahat girsin diye 12.6 mm genişlik
  g.subBox(-P.wall, 0, 7.1, 19.7, 3.2, bodyH);

  // Alt/Yan Reset Tuşu Erişim Çentiği (Y = -2.2..0, X = 6.2..10.2, Z = 4.0..18.0 -> desteksiz)
  g.subBox(6.2, 10.2, -P.wall, 0, 4.0, bodyH);

  // Kartın içine otururken hizalanması için arka köşe kapak geçme kanalı zaten inL x inW içinde
  return g.buildMesh();
}

// ============================================================================
// PARÇA 2A: DÜZ ARKA KAPAK (02a_arka_kapak_duz.stl)
// Baskı yönü: Düz arka yüz tablaya yapışık -> SIFIR DESTEK!
// Not: 4 adet güvenli köşe basma ayağı lehimli pin sıralarına (X=17..51) HİÇ DEĞMEDEN
//      PCB'yi ön çerçeveye hafifçe sabitler!
// ============================================================================
function buildFlatBackLid() {
  const g = new GridSolid();
  const fit = 0.25; // Geçme toleransı (ABS/ASA için tatlı sıkı geçme)

  // Dış kapak plakası (Z = 0 .. 2.0 mm -> tablada)
  g.addBox(-P.wall, inL + P.wall, -P.wall, inW + P.wall, 0, P.lidThick);

  // Köşe pahları (ön gövdeyle birebir eşleşir)
  const ch = 0.8;
  g.subBox(-P.wall, -P.wall + ch, -P.wall, -P.wall + ch, 0, P.lidThick);
  g.subBox(inL + P.wall - ch, inL + P.wall, -P.wall, -P.wall + ch, 0, P.lidThick);
  g.subBox(-P.wall, -P.wall + ch, inW + P.wall - ch, inW + P.wall, 0, P.lidThick);
  g.subBox(inL + P.wall - ch, inL + P.wall, inW + P.wall - ch, inW + P.wall, 0, P.lidThick);

  // İç geçme çerçevesi (Z = 2.0 .. 4.4 mm, 2.4 mm yükseklik)
  const lipH = P.lidThick + 2.4;
  g.addBox(fit, inL - fit, fit, inW - fit, P.lidThick, lipH);
  // İç geçme çerçevesinin ortasını oy (lehimli pinler için 100% açık havuz!)
  g.subBox(fit + 1.8, inL - fit - 1.8, fit + 1.8, inW - fit - 1.8, P.lidThick, lipH);

  // USB-C üst boşluğunu kapatan yan duvar kulakçığı (Z = 2.0 .. 9.6 mm -> USB-C için 7.2 mm açıklık bırakır)
  g.addBox(-P.wall, fit, 7.3, 19.5, P.lidThick, P.lidThick + 7.4);

  // Reset yan duvar çentiğini kapatan kulakçık (3.0 mm ince iğne deliği kalacak şekilde)
  g.addBox(6.4, 10.0, -P.wall, fit, P.lidThick, P.lidThick + 8.8);

  // Güvenli PCB Sabitleme Ayakları (Pin sıralarının DIŞINDA: X=57.5..60.5 sağ uç ve X=1.2..3.6 sol uç)
  // Toplam iç boşluk 14.2 mm; PCB arkası Z_front=6.0 mm'de => kapak iç yüzünden 10.2 mm yükselir!
  const pinClearPostH = P.lidThick + 9.8; // 0.4 mm yumuşak boşluk (ister ince köpük bant konabilir)
  // Sağ uçta (pinlerin bittiği yerden sonra, X=57.5..60.5) 2 ayak
  g.addBox(57.5, 60.5, 3.0, 6.5, P.lidThick, pinClearPostH);
  g.addBox(57.5, 60.5, 20.3, 23.8, P.lidThick, pinClearPostH);
  // Sol uçta (USB-C'nin iki yanında, butonların arkasında, pinlerin başlamadığı yer X=1.5..4.5) 2 ayak
  g.addBox(1.5, 4.5, 2.5, 5.5, P.lidThick, pinClearPostH);
  g.addBox(1.5, 4.5, 21.3, 24.3, P.lidThick, pinClearPostH);

  // Yazın araç içinde ESP32-S3 ısınmasın diye 5 adet ince havalandırma yarığı
  for (let i = 0; i < 5; i++) {
    const sx = 16.0 + i * 7.0;
    g.subBox(sx, sx + 2.4, 7.0, 19.8, 0, P.lidThick);
  }

  return g.buildMesh();
}

// ============================================================================
// PARÇA 2B: CLIO 4 KONSOL İÇİN 15° EĞİMLİ STANDLI ARKA KAPAK
// (02b_arka_kapak_15derece_clio4.stl)
// Düz arka kapağın sırtına 3M VHB bant yapıştırmaya hazır, sürücüye doğru
// 15° yukarı bakan entegre ayak ekler!
// ============================================================================
function buildAngledClio4BackLid() {
  // Temel kapak geometrisini oluştur (Z=0 arka dış yüz, Z>0 içine bakan kısım)
  const baseTris = buildFlatBackLid();

  // Kapak + 15° takoz ayağı tek parça (monolitik) birleştirmek için ayrı temiz takoz
  // Takoz: Z = 0 düzleminden Z = -h(y) yönüne uzanır; alt yüzeyi tam 15° eğimli düzlemdir!
  // Clio 4 konsoluna yapıştırıldığında ekran yukarı (sürücüye) 15° açıyla bakar.
  const wedge = new GridSolid();
  // Stand ayak alanı: X = 6 .. 56.8 (50.8 mm genişlik), Y = -2.2 .. 29.0 (tam yükseklik)
  // Z = -10 .. 0 aralığını tanımlayıp Z = -10 düzlemini 15° eğime dönüştüreceğiz
  wedge.addBox(6.0, 56.8, -P.wall, inW + P.wall, -10.0, 0.0);

  // Düz kapağın dış arka yüzündeki (-Z=0) kesişim bölgesini paylaşan tek GridSolid kuralım ki
  // %100 tek parça (single closed manifold shell) olsun!
  const g = new GridSolid();
  const fit = 0.25;
  const ch = 0.8;

  // Ana arka kapak plakası (Z = 0 .. 2.0)
  g.addBox(-P.wall, inL + P.wall, -P.wall, inW + P.wall, 0, P.lidThick);
  g.subBox(-P.wall, -P.wall + ch, -P.wall, -P.wall + ch, 0, P.lidThick);
  g.subBox(inL + P.wall - ch, inL + P.wall, -P.wall, -P.wall + ch, 0, P.lidThick);
  g.subBox(-P.wall, -P.wall + ch, inW + P.wall - ch, inW + P.wall, 0, P.lidThick);
  g.subBox(inL + P.wall - ch, inL + P.wall, inW + P.wall - ch, inW + P.wall, 0, P.lidThick);

  // İç geçme çerçevesi
  const lipH = P.lidThick + 2.4;
  g.addBox(fit, inL - fit, fit, inW - fit, P.lidThick, lipH);
  g.subBox(fit + 1.8, inL - fit - 1.8, fit + 1.8, inW - fit - 1.8, P.lidThick, lipH);

  // USB-C & Reset kulakçıkları
  g.addBox(-P.wall, fit, 7.3, 19.5, P.lidThick, P.lidThick + 7.4);
  g.addBox(6.4, 10.0, -P.wall, fit, P.lidThick, P.lidThick + 8.8);

  // Güvenli PCB sabitleme ayakları (pinlere değmez)
  const pinClearPostH = P.lidThick + 9.8;
  g.addBox(57.5, 60.5, 3.0, 6.5, P.lidThick, pinClearPostH);
  g.addBox(57.5, 60.5, 20.3, 23.8, P.lidThick, pinClearPostH);
  g.addBox(1.5, 4.5, 2.5, 5.5, P.lidThick, pinClearPostH);
  g.addBox(1.5, 4.5, 21.3, 24.3, P.lidThick, pinClearPostH);

  // 15° Konsol Stand Ayağı (Z = -1.0 .. 0.0 -> dönüşümle alt yüz 15° eğimli düz 3M VHB tabanı olur!)
  // Y = -2.2 (alt kenar) noktasında ince (3.0 mm), Y = 29.0 (üst kenar) noktasında derin (11.4 mm) -> 15° yukarı bakış!
  g.addBox(8.0, 54.8, -P.wall, inW + P.wall, -1.0, 0.0);
  // Standın ortasını hafiflet ve kablo/hava boşluğu bırak
  g.subBox(14.0, 48.8, 3.0, 24.0, -1.0, 0.0);

  const tan15 = Math.tan((15 * Math.PI) / 180); // ~0.26795
  const yMin = -P.wall;

  const tris = g.buildMesh((x, y, z) => {
    if (z < -0.5) {
      // Alt tabanı tam 15° eğimli düzleme oturt (3M VHB bant yapıştırma yüzeyi)
      const depthAtY = 2.8 + (y - yMin) * tan15;
      return [x, y, -depthAtY];
    }
    return [x, y, z];
  });

  // 15° eğimli tabanı baskı tablasına tam yatay (Z=const) oturtmak için +15° X ekseni etrafında döndür (SIFIR DESTEK!)
  // Kanıt: z = -(2.8 + (y - yMin)*tan(15°)) => y*sin(+15°) + z*cos(+15°) = sabit!
  const rad = (15 * Math.PI) / 180;
  const cosA = Math.cos(rad), sinA = Math.sin(rad);
  return tris.map((t) =>
    t.map(([x, y, z]) => {
      const ny = y * cosA - z * sinA;
      const nz = y * sinA + z * cosA;
      return [x, ny, nz];
    })
  );
}

// ============================================================================
// PARÇA 3: 2 ADET GEÇMELİ TUŞ KAPAĞI (03_tus_kapaklari_2adet.stl)
// İçten bırakılır; geniş flanşı sayesinde ön delikten dışarı düşmez!
// ============================================================================
function buildButtonCaps() {
  const makeCap = (offsetX) => {
    const g = new GridSolid();
    // İç flanş (kasanın içinden tutulur, düşmez): 6.8 x 6.8 x 1.0 mm
    g.addBox(offsetX, offsetX + 6.8, 0, 6.8, 0, 1.0);
    // Dışa çıkan basma pimi (5.2mm deliğe 0.3mm toleransla 4.6x4.6mm, 2.4mm yükseklik -> 0.6mm dışarı taşar)
    g.addBox(offsetX + 1.1, offsetX + 5.7, 1.1, 5.7, 1.0, 3.4);
    return g.buildMesh();
  };
  return mergeMeshes(makeCap(0), makeCap(10.0));
}

// ============================================================================
// ÇALIŞTIR VE TÜM STL DOSYALARINI DOĞRULA
// ============================================================================
console.log('=== Clio 4 LilyGO T-Display-S3 (Pinli) 3D Kasa STL Üretimi ===\n');
writeAndVerifySTL('01_on_govde_kasa.stl', buildFrontCase());
writeAndVerifySTL('02a_arka_kapak_duz.stl', buildFlatBackLid());
writeAndVerifySTL('02b_arka_kapak_15derece_clio4.stl', buildAngledClio4BackLid());
writeAndVerifySTL('03_tus_kapaklari_2adet.stl', buildButtonCaps());
console.log('\nTüm STL dosyaları %100 su geçirmez (manifold) olarak üretildi!');
