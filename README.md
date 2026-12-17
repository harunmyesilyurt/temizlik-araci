# Temizlik Aracı

Windows 10/11 için tek pencerelik bakım aracı. Diskte yer açar, gereksiz büyük programları bulur, belleği yiyen süreçleri gösterir, program güncellemelerini ve bilgisayarın güvenlik durumunu tek yerde toplar.

**Hiçbir şeyi kendiliğinden silmez.** Sen işaretlersin, düğmeye basarsın, çıkan onay penceresinde ne silineceğini görüp onaylarsın.

## Sekmeler

| Sekme | Ne yapar |
|---|---|
| **Disk temizliği** | Temp, tarayıcı önbellekleri, npm/pip/uv/Gradle/NuGet önbellekleri, Windows Update artıkları, çökme dökümleri, Unity `Library`/`Build` klasörleri, eski `node_modules`, Android emülatörleri, İndirilenler'deki eski kurulum dosyaları, 300 MB üstü eski dosyalar, Geri Dönüşüm Kutusu. Kullanımda olanlar **kilitli** görünür ve seçilemez. |
| **Programlar ve oyunlar** | Kurulu programlar ile Steam ve Epic oyunları, boyutları ve son oynama tarihleriyle. Seçtiğini kendi kaldırıcısıyla kaldırır. |
| **Bellek** | En çok bellek kullanan 20 süreç ve onları neyin başlattığı. Seçtiklerini kapatır; Docker + WSL'i tek tıkla durdurur. |
| **Güncellemeler** | `winget` ile güncellenebilir programları listeler. Güvenlik açısından önemli olanlar (Git, Node.js, .NET, Python, tarayıcılar, WinRAR, sürücüler…) en üstte ve işaretli gelir. Tek yönetici onayıyla hepsini kurar. İstemediğin güncellemeyi yoksayabilirsin. |
| **Güvenlik** | Defender (gerçek zamanlı koruma, tanımlar, son taramalar, bulunan tehditler, istisnalar), güvenlik duvarı, UAC, proxy ve hosts dosyası kontrolleri. Hızlı tarama, tam tarama ve tanım güncellemesi düğmeleri. |

Üstteki bant disk ve bellek durumunu gösterir. Güvenlik sorunu ya da bekleyen güvenlik güncellemesi varsa kırmızı uyarı çıkar; uyarıya tıklayınca ilgili sekme açılır.

Arama kutusu bütün listeleri süzer. Sütun başlığına tıklayınca liste o sütuna göre sıralanır.

## Kurulum

1. Zip dosyasını indirdiysen önce **sağ tık → Özellikler → "Engellemeyi kaldır"** kutusunu işaretle, sonra bir klasöre çıkar (ör. `Belgeler\Temizlik-Araci`).
2. `Baslat.cmd` dosyasına çift tıkla.
3. İstersen `Kisayol-Olustur.cmd` ile masaüstüne kısayol koy.

Bazı temizlikler (Windows Update önbelleği, çökme dökümleri gibi) ve Defender istisnalarını görmek **yönetici** ister: penceredeki **"Yönetici olarak aç"** düğmesini kullan.

Gereken: Windows 10/11, Windows PowerShell 5.1 (Windows'ta hazır gelir). Güncellemeler sekmesi için `winget` (Microsoft Store'daki "Uygulama Yükleyicisi"; Windows 11'de hazır gelir).

## Ayarlar (`ayarlar.json`)

İlk açılışta aracın klasöründe oluşturulur. İstediğin zaman Not Defteri ile düzenleyebilirsin; örnek için `ayarlar.ornek.json` dosyasına bak. `%USERPROFILE%` gibi ortam değişkenleri kullanılabilir.

| Ayar | Anlamı |
|---|---|
| `ProjeKlasorleri` | Unity projelerinin aranacağı klasörler. |
| `KorunanKlasorler` | Araç bu klasörlere ve içlerine **asla** dokunmaz. |
| `KorunanDesenler` | Yolunda bu kelimelerden biri geçen hiçbir şeye dokunulmaz (ör. `"yedek"`). Düzenli ifade (regex) olarak yorumlanır. |

Steam klasörü, Docker verisi, `.ssh` anahtarları ve Windows sistem klasörleri ayardan bağımsız olarak her zaman korunur.

## Dosyalar

| Dosya | |
|---|---|
| `Temizlik.ps1` | Aracın kendisi |
| `Baslat.cmd` | Aracı açar |
| `Kisayol-Olustur.cmd` | Masaüstüne kısayol koyar |
| `ayarlar.ornek.json` | Örnek ayarlar |
| `temizlik-kaydi.txt` | Yapılan her temizlik, kaldırma ve güncellemenin kaydı (araç oluşturur) |
