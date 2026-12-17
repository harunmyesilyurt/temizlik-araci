# Temizlik Aracı — disk, program/oyun, bellek, güncelleme ve güvenlik kontrolü; seçmeli temizlik
# Hiçbir şey otomatik silinmez: kullanıcı işaretler, "Temizle"ye basar, onaylar.
# Tarama arka planda paralel çalışır; bulunanlar geldikçe listeye eklenir.
# Kişisel ayarlar (proje klasörleri, korunan yollar) ayarlar.json dosyasındadır; ilk açılışta oluşturulur.
# İsteğe bağlı: -Sekme Güncellemeler / Güvenlik / Bellek … ile doğrudan o sekmede açılır.
param([string]$Sekme)

# Siyah konsol penceresini gizle (yalnızca araç penceresi görünsün)
Add-Type -Name Win -Namespace Konsol -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);'
[void][Konsol.Win]::ShowWindow([Konsol.Win]::GetConsoleWindow(), 0)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Collections.Generic;
public class TaraHit { public string Path; public long Size; public DateTime Write; public int Kind; }
public static class Tara {
    static long SizeSeq(DirectoryInfo r) {
        long total = 0;
        var st = new Stack<DirectoryInfo>(); st.Push(r);
        while (st.Count > 0) {
            var d = st.Pop();
            try { foreach (var f in d.EnumerateFiles()) { try { total += f.Length; } catch {} } } catch {}
            try { foreach (var s in d.EnumerateDirectories()) { if ((s.Attributes & FileAttributes.ReparsePoint) == 0) st.Push(s); } } catch {}
        }
        return total;
    }
    // Klasör boyutu: alt klasörler paralel ölçülür (bağlantıları izlemez, erişim hatalarını atlar)
    public static long DirSize(string path) {
        DirectoryInfo r;
        try { r = new DirectoryInfo(path); if (!r.Exists) return 0; } catch { return 0; }
        long total = 0;
        try { foreach (var f in r.EnumerateFiles()) { try { total += f.Length; } catch {} } } catch {}
        var subs = new List<DirectoryInfo>();
        try { foreach (var s in r.EnumerateDirectories()) { if ((s.Attributes & FileAttributes.ReparsePoint) == 0) subs.Add(s); } } catch {}
        long sum = 0;
        System.Threading.Tasks.Parallel.ForEach(subs, new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism = 6 },
            s => { long v = SizeSeq(s); System.Threading.Interlocked.Add(ref sum, v); });
        return total + sum;
    }

    static bool Skip(string full, string[] skip) {
        foreach (var p in skip) { if (full.StartsWith(p, StringComparison.OrdinalIgnoreCase)) return true; }
        return false;
    }
    static void Files(DirectoryInfo d, long bigMin, DateTime oldBefore, System.Collections.Concurrent.ConcurrentBag<TaraHit> hits) {
        try {
            foreach (var f in d.EnumerateFiles()) {
                try {
                    string ext = f.Extension.ToLowerInvariant();
                    if (ext == ".crdownload" || ext == ".part") { hits.Add(new TaraHit { Path = f.FullName, Size = f.Length, Write = f.LastWriteTime, Kind = 2 }); }
                    else if (f.Length >= bigMin && f.LastWriteTime < oldBefore) { hits.Add(new TaraHit { Path = f.FullName, Size = f.Length, Write = f.LastWriteTime, Kind = 0 }); }
                } catch {}
            }
        } catch {}
    }
    // Alt klasörleri süzer: atlananları eler, node_modules'u kaydeder, geri kalanları döndürür
    static List<DirectoryInfo> Subs(DirectoryInfo d, string[] skip, DateTime nmBefore, System.Collections.Concurrent.ConcurrentBag<TaraHit> hits, List<DirectoryInfo> nm) {
        var list = new List<DirectoryInfo>();
        try {
            foreach (var s in d.EnumerateDirectories()) {
                if ((s.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                if (Skip(s.FullName, skip)) continue;
                string n = s.Name.ToLowerInvariant();
                if (n == "node_modules") { if (s.LastWriteTime < nmBefore) nm.Add(s); continue; }
                if (n == ".venv" || n == "venv" || n == "__pycache__" || n == ".git") continue;
                if ((n == "library" || n == "temp") && Directory.Exists(Path.Combine(d.FullName, "ProjectSettings"))) continue;
                list.Add(s);
            }
        } catch {}
        return list;
    }
    // Tek geçişte: büyük+eski dosyalar (0), eski node_modules (1), yarım indirmeler (2). İlk iki seviyeden sonrası paralel.
    public static List<TaraHit> Walk(string root, long bigMin, DateTime oldBefore, DateTime nmBefore, string[] skip) {
        var hits = new System.Collections.Concurrent.ConcurrentBag<TaraHit>();
        var nm = new List<DirectoryInfo>();
        var work = new List<DirectoryInfo>();
        DirectoryInfo r;
        try { r = new DirectoryInfo(root); } catch { return new List<TaraHit>(); }
        Files(r, bigMin, oldBefore, hits);
        foreach (var a in Subs(r, skip, nmBefore, hits, nm)) {
            Files(a, bigMin, oldBefore, hits);
            foreach (var b in Subs(a, skip, nmBefore, hits, nm)) {
                Files(b, bigMin, oldBefore, hits);
                work.AddRange(Subs(b, skip, nmBefore, hits, nm));
            }
        }
        var nmBag = new System.Collections.Concurrent.ConcurrentBag<DirectoryInfo>(nm);
        System.Threading.Tasks.Parallel.ForEach(work, new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism = 8 }, w => {
            var st = new Stack<DirectoryInfo>(); st.Push(w);
            var local = new List<DirectoryInfo>();
            while (st.Count > 0) {
                var d = st.Pop();
                Files(d, bigMin, oldBefore, hits);
                local.Clear();
                foreach (var s in Subs(d, skip, nmBefore, hits, local)) st.Push(s);
                foreach (var x in local) nmBag.Add(x);
            }
        });
        System.Threading.Tasks.Parallel.ForEach(nmBag, new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism = 4 },
            x => hits.Add(new TaraHit { Path = x.FullName, Size = SizeSeq(x), Write = x.LastWriteTime, Kind = 1 }));
        return new List<TaraHit>(hits);
    }
}
"@

$ErrorActionPreference = 'SilentlyContinue'
$Home_    = $env:USERPROFILE
$Temp     = Join-Path $env:LOCALAPPDATA 'Temp'
# Kayıtlar, tarama sonuçları ve ayarlar aracın kendi klasöründe tutulur (taşınabilir)
$AppDir   = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$LogDir   = $AppDir
$LogFile  = Join-Path $LogDir 'temizlik-kaydi.txt'
$IsAdmin  = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# ---------- Kişisel ayarlar (ayarlar.json) ----------
# İlk açılışta bu bilgisayara göre oluşturulur; sonra elle düzenlenebilir. Ortam değişkenleri (%USERPROFILE% gibi) kullanılabilir.
$AyarDosyasi = Join-Path $AppDir 'ayarlar.json'
if (-not (Test-Path $AyarDosyasi)) {
    $aday = @('%USERPROFILE%\Desktop\Projeler', '%USERPROFILE%\source\repos', '%USERPROFILE%\Projects', '%USERPROFILE%\Documents\Projects')
    $varsayilan = [ordered]@{
        ProjeKlasorleri  = @($aday | Where-Object { Test-Path ([Environment]::ExpandEnvironmentVariables($_)) })
        KorunanKlasorler = @()
        KorunanDesenler  = @()
    }
    $varsayilan | ConvertTo-Json | Set-Content -Path $AyarDosyasi -Encoding UTF8
}
$Ayar = $null; try { $Ayar = Get-Content -Path $AyarDosyasi -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
function Get-AyarListe($ad) { @(@($Ayar.$ad) | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_).TrimEnd('\') }) }
$ProjeKlasorleri = Get-AyarListe 'ProjeKlasorleri'
$KorunanDesenler = @(@($Ayar.KorunanDesenler) | Where-Object { $_ })
$KorunanDesen    = if ($KorunanDesenler.Count) { '(' + ($KorunanDesenler -join '|') + ')' } else { $null }

# Asla silinmeyecek yollar (alt klasörleri dahil): sabit güvenli liste + ayarlardaki kişisel liste
$Korunan = @(
    'C:\Program Files (x86)\Steam',
    (Join-Path $env:LOCALAPPDATA 'Docker'),
    (Join-Path $Home_ '.ssh'),
    (Join-Path $Temp 'claude'),
    (Join-Path $env:LOCALAPPDATA 'Claude-Data'),
    (Join-Path $Home_ '.claude'),
    'C:\Windows\System32', 'C:\Program Files\WindowsApps'
) + (Get-AyarListe 'KorunanKlasorler')

# ---------- Arka plan işçileri için ortak yardımcılar ----------
$Yardimcilar = @'
function Test-Korunan($p) {
    foreach ($k in $Korunan) { if ($p -like "$k*") { return $true } }
    if ($p -match '\\\.ssh(\\|$)') { return $true }
    if ($KorunanDesen -and $p -match $KorunanDesen) { return $true }
    return $false
}
function Get-Boyut($paths) { $t = 0; foreach ($p in @($paths)) { if (Test-Path -LiteralPath $p -PathType Leaf) { $t += (Get-Item -LiteralPath $p -Force).Length } else { $t += [Tara]::DirSize($p) } }; return $t }
function New-Oge {
    param($Grup, $Ad, $Aciklama, $Yollar, $Yontem = 'kalici', $Kilit = $null, [switch]$Admin, $MinMB = 20)
    $Yollar = @(@($Yollar) | Where-Object { $_ -and (Test-Path -LiteralPath $_) -and -not (Test-Korunan $_) })
    if ($Yollar.Count -eq 0) { return }
    $b = Get-Boyut $Yollar
    if ($b -lt ($MinMB * 1MB)) { return }
    if ($Admin -and -not $IsAdmin -and -not $Kilit) { $Kilit = 'Yönetici olarak açman gerekiyor (üstteki düğme)' }
    [pscustomobject]@{ Tur = 'oge'; Grup = $Grup; Ad = $Ad; Aciklama = $Aciklama; Yollar = $Yollar; Yontem = $Yontem; Boyut = $b; Kilit = $Kilit }
}
function Get-Surecler { Get-CimInstance Win32_Process | Select-Object ProcessId, Name, CommandLine, ExecutablePath }
'@

# ---------- Tarama bölümleri (her biri ayrı iş parçacığında çalışır) ----------
$Bolumler = [ordered]@{}

$Bolumler['Sistem önbellekleri'] = {
    $g = 'Önbellek ve geçici dosyalar'
    # Visual Studio kurucusunun bıraktıkları
    $vsCalisiyor = Get-Process | Where-Object { $_.Name -match '^(vs_installer|vs_installershell|setup|InstallCleanup)$' }
    $vs = Get-ChildItem -LiteralPath $Temp -Directory -Force | Where-Object {
        $_.Name -match '^[a-z0-9]{8}(\.[a-z0-9]{3})?$' -and (
            (Test-Path (Join-Path $_.FullName 'feedback.exe')) -or (Test-Path (Join-Path $_.FullName 'InstallCleanup.exe')) -or
            (Get-ChildItem -LiteralPath $_.FullName -Depth 1 -Force -File | Where-Object { $_.Extension -in '.vsman', '.vsix', '.msi', '.cab' } | Select-Object -First 1))
    } | ForEach-Object FullName
    New-Oge $g 'Visual Studio kurucu artıkları' 'Her birkaç saatte bir birikir. Güvenle silinir.' $vs 'kalici' $(if ($vsCalisiyor) { 'Visual Studio kurucusu çalışıyor' })
    $sinir = (Get-Date).AddDays(-2)
    $eski = Get-ChildItem -LiteralPath $Temp -Force | Where-Object { $_.LastWriteTime -lt $sinir -and $_.Name -ne 'claude' -and ($vs -notcontains $_.FullName) } | ForEach-Object FullName
    New-Oge $g 'Kullanıcı geçici dosyaları (2 günden eski)' 'Temp klasörü. Kullanımda olanlar atlanır.' $eski
    New-Oge $g 'Windows geçici dosyaları' 'C:\Windows\Temp içeriği.' 'C:\Windows\Temp' 'icerik' -Admin
    New-Oge $g 'Windows Update indirme önbelleği' 'Yüklenmiş güncellemelerin indirme dosyaları.' 'C:\Windows\SoftwareDistribution\Download' 'wu' -Admin
    New-Oge $g 'Teslim İyileştirme önbelleği' 'Windows güncellemelerini paylaşmak için tutulan dosyalar.' 'C:\Windows\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache' 'icerik' -Admin
    New-Oge $g 'Çökme dökümleri' 'Program çöktüğünde oluşan rapor dosyaları.' @((Join-Path $env:LOCALAPPDATA 'CrashDumps'), 'C:\Windows\Minidump', 'C:\Windows\MEMORY.DMP') 'icerik' -Admin
    New-Oge $g 'Windows hata raporları' 'Microsoft''a gönderilmiş/bekleyen hata raporları.' @('C:\ProgramData\Microsoft\Windows\WER\ReportArchive', 'C:\ProgramData\Microsoft\Windows\WER\ReportQueue', (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER')) 'icerik' -Admin
    New-Oge $g 'Ekran kartı gölgelendirici önbelleği' 'NVIDIA / DirectX önbelleği. Oyunlar ilk açılışta yeniden oluşturur.' @((Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache'), (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache'), (Join-Path $env:LOCALAPPDATA 'D3DSCache')) 'icerik'
}

$Bolumler['Tarayıcı önbellekleri'] = {
    $g = 'Önbellek ve geçici dosyalar'
    foreach ($t in @(@{ Ad = 'Chrome'; Kok = (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'); Proc = 'chrome' }, @{ Ad = 'Edge'; Kok = (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data'); Proc = 'msedge' })) {
        if (-not (Test-Path $t.Kok)) { continue }
        $yollar = Get-ChildItem -LiteralPath $t.Kok -Directory -Force | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' } | ForEach-Object {
            foreach ($c in 'Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage') { Join-Path $_.FullName $c } }
        $not = if (Get-Process $t.Proc) { "$($t.Ad) açık: kullanılan dosyalar atlanır." } else { 'Siteler ilk açılışta biraz yavaş yüklenir.' }
        New-Oge $g "$($t.Ad) önbelleği" $not $yollar 'icerik'
    }
}

$Bolumler['Geliştirici önbellekleri'] = {
    $g = 'Önbellek ve geçici dosyalar'
    New-Oge $g 'uv önbelleği (Python)' 'Gerektiğinde yeniden indirilir.' (Join-Path $env:LOCALAPPDATA 'uv\cache') 'icerik' $(if (Get-Process uv) { 'uv şu an çalışıyor' })
    New-Oge $g 'pip önbelleği' 'Gerektiğinde yeniden indirilir.' (Join-Path $env:LOCALAPPDATA 'pip\cache') 'icerik'
    New-Oge $g 'npm önbelleği' 'Gerektiğinde yeniden indirilir.' (Join-Path $env:LOCALAPPDATA 'npm-cache\_cacache') 'icerik' $(if (Get-Process node) { 'node çalışıyor' })
    New-Oge $g 'Gradle önbelleği' 'Android derlemelerinde yeniden indirilir.' (Join-Path $Home_ '.gradle\caches') 'icerik' $(if (Get-Process java) { 'java/Gradle çalışıyor' })
    New-Oge $g 'NuGet önbelleği' '.NET paketleri; gerektiğinde yeniden indirilir.' @((Join-Path $Home_ '.nuget\packages'), (Join-Path $env:LOCALAPPDATA 'NuGet\v3-cache')) 'icerik' $(if (Get-Process devenv, dotnet) { 'Visual Studio / dotnet çalışıyor' })
    New-Oge $g 'Hugging Face / genel önbellek (.cache)' 'İndirilmiş modeller burada olabilir; kullanıyorsan silme.' (Join-Path $Home_ '.cache') 'cop' $null -MinMB 200
}

$Bolumler['Unity projeleri'] = {
    $g = 'Geliştirme ve projeler'
    $procs = Get-Surecler
    foreach ($Projeler in @($ProjeKlasorleri | Where-Object { Test-Path $_ })) {
        $unity = Get-ChildItem -LiteralPath $Projeler -Directory -Force | Where-Object { -not (Test-Korunan $_.FullName) } | ForEach-Object {
            if ((Test-Path (Join-Path $_.FullName 'Assets')) -and (Test-Path (Join-Path $_.FullName 'ProjectSettings'))) { $_.FullName }
            else { Get-ChildItem -LiteralPath $_.FullName -Directory -Force | Where-Object { (Test-Path (Join-Path $_.FullName 'Assets')) -and (Test-Path (Join-Path $_.FullName 'ProjectSettings')) } | ForEach-Object FullName }
        }
        foreach ($proj in $unity) {
            $ad = Split-Path $proj -Leaf
            $kul = @($procs | Where-Object { ([string]$_.CommandLine + ' ' + [string]$_.ExecutablePath).IndexOf($proj, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | ForEach-Object { "$($_.Name) ($($_.ProcessId))" })
            $kilit = if (Test-Path (Join-Path $proj 'Temp\UnityLockfile')) { 'Unity bu projeyi açık tutuyor' } elseif ($kul.Count) { 'Kullanan: ' + ($kul -join ', ') } else { $null }
            New-Oge $g "Unity: $ad — Library" 'Unity yeniden oluşturur (ilk açılış uzun sürer). Bu projede çalışan bir Claude oturumu varsa önce onu bitir.' (Join-Path $proj 'Library') 'kalici' $kilit
            New-Oge $g "Unity: $ad — Build" 'Derlenmiş oyun çıktısı. Gerekirse yeniden derlenir.' (Join-Path $proj 'Build') 'cop' $kilit
        }
    }
}

$Bolumler['Android'] = {
    $g = 'Geliştirme ve projeler'
    # Android emülatörleri
    $emuAcik = Get-Process | Where-Object { $_.Name -match '^(emulator|qemu-system.*)$' }
    Get-ChildItem (Join-Path $Home_ '.android\avd') -Filter '*.avd' -Directory -Force | ForEach-Object {
        $ini = [IO.Path]::ChangeExtension($_.FullName, '.ini')
        New-Oge $g "Android emülatörü: $($_.BaseName)" 'Sanal telefonun diski. Silinirse Android Studio''dan yeniden oluşturulur.' @($_.FullName, $ini) 'kalici' $(if ($emuAcik) { 'Emülatör çalışıyor' }) -MinMB 200
    }
    # Android SDK sistem imajları (emülatörler bunlardan açılır)
    $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk\system-images'
    Get-ChildItem $sdk -Directory -Force | ForEach-Object { Get-ChildItem $_.FullName -Directory -Force } | ForEach-Object { Get-ChildItem $_.FullName -Directory -Force } | ForEach-Object {
        New-Oge $g "Android sistem imajı: $(($_.FullName.Substring($sdk.Length + 1)) -replace '\\', ' / ')" 'Emülatör kullanmıyorsan gereksiz. Android Studio > SDK Manager''dan geri yüklenir.' $_.FullName 'kalici' $(if ($emuAcik) { 'Emülatör çalışıyor' }) -MinMB 300
    }
}

$Bolumler['Büyük ve eski dosyalar'] = {
    $g = 'Büyük ve eski dosyalar'
    $skip = @((Join-Path $Home_ 'AppData'), (Join-Path $Home_ '.android')) + $Korunan
    $hits = [Tara]::Walk($Home_, 300MB, (Get-Date).AddDays(-60), (Get-Date).AddDays(-30), [string[]]$skip)
    foreach ($h in $hits) {
        if (Test-Korunan $h.Path) { continue }
        $rel = $h.Path.Substring($Home_.Length + 1)
        switch ($h.Kind) {
            0 { [pscustomobject]@{ Tur = 'oge'; Grup = $g; Ad = $rel; Aciklama = "Büyük dosya, son değişiklik $($h.Write.ToString('dd.MM.yyyy')). Gerekli olabilir, kontrol et."; Yollar = @($h.Path); Yontem = 'cop'; Boyut = $h.Size; Kilit = $null } }
            1 { if ($h.Size -ge 50MB) { [pscustomobject]@{ Tur = 'oge'; Grup = 'Geliştirme ve projeler'; Ad = "node_modules: $(Split-Path $rel -Parent)"; Aciklama = "30+ gündür dokunulmamış. Projede 'npm install' ile geri gelir."; Yollar = @($h.Path); Yontem = 'kalici'; Boyut = $h.Size; Kilit = $null } } }
            2 { if ($h.Write -lt (Get-Date).AddDays(-1)) { [pscustomobject]@{ Tur = 'oge'; Grup = 'Uygulama ve indirme artıkları'; Ad = "Yarım indirme: $rel"; Aciklama = 'Tamamlanmamış indirme (1 günden eski).'; Yollar = @($h.Path); Yontem = 'cop'; Boyut = $h.Size; Kilit = $null } } }
        }
    }
    # İndirilenler'deki eski kurulum dosyaları ve arşivler
    $dl = Join-Path $Home_ 'Downloads'
    $kur = Get-ChildItem -LiteralPath $dl -File -Force | Where-Object { $_.Extension -in '.exe', '.msi', '.iso', '.zip', '.rar', '.7z' -and $_.LastWriteTime -lt (Get-Date).AddDays(-30) -and -not (Test-Korunan $_.FullName) } | ForEach-Object FullName
    New-Oge 'Uygulama ve indirme artıkları' 'İndirilenler: eski kurulum dosyaları ve arşivler (30+ gün)' 'Çoğu bir kez kullanılıp unutulur. Geri Dönüşüm''e gider.' $kur 'cop'
    # C:\ kökündeki sistem dışı klasörler
    $sistem = 'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users', 'Recovery', 'System Volume Information', 'PerfLogs', 'Documents and Settings', 'Intel', 'AMD', 'NVIDIA', 'OneDriveTemp', 'Config.Msi', '$Recycle.Bin', '$WinREAgent', '$SysReset', 'inetpub', 'XboxGames'
    Get-ChildItem C:\ -Directory -Force | Where-Object { $sistem -notcontains $_.Name } | ForEach-Object {
        New-Oge 'Uygulama ve indirme artıkları' "C:\$($_.Name)" 'C: kökünde, bir programın veya elle oluşturulmuş klasör. İçine bakmadan silme.' $_.FullName 'cop' $null -MinMB 100
    }
    if (Test-Path 'C:\Windows.old') { New-Oge 'Önbellek ve geçici dosyalar' 'Windows.old (eski Windows kurulumu)' 'Güncellemeden kalan eski Windows. Geri dönmeyeceksen silinir.' 'C:\Windows.old' 'kalici' $null -Admin }
}

$Bolumler['Uygulama artıkları'] = {
    $g = 'Uygulama ve indirme artıkları'
    New-Oge $g 'Prime Video eski dosyaları' 'Uygulamada görünmeyen eski indirme parçaları.' (Join-Path $env:LOCALAPPDATA 'Packages\AmazonVideo.PrimeVideo_pwbj9vvecjh7j\LocalState\xp') 'cop' $(if (Get-Process | Where-Object Name -match 'PrimeVideo|Amazon') { 'Prime Video açık' })
    $steamApps = 'C:\Program Files (x86)\Steam\steamapps'
    $steamAcik = if (Get-Process steam) { 'Steam açık' } else { $null }
    # Steam klasörü korunuyor; yalnızca bu iki artık klasör için istisna (Test-Korunan'ı atlamak için doğrudan nesne oluşturuluyor)
    foreach ($s in @(@{ Ad = 'Steam indirme artıkları'; Ac = 'Yarım kalmış oyun indirmeleri/güncellemeleri.'; Y = @("$steamApps\downloading", "$steamApps\temp"); Min = 20MB },
                     @{ Ad = 'Steam gölgelendirici önbelleği'; Ac = 'Oyunlar ilk açılışta yeniden oluşturur.'; Y = @("$steamApps\shadercache"); Min = 100MB })) {
        $y = @($s.Y | Where-Object { Test-Path $_ }); if (-not $y) { continue }
        $b = 0; foreach ($p in $y) { $b += [Tara]::DirSize($p) }
        if ($b -ge $s.Min) { [pscustomobject]@{ Tur = 'oge'; Grup = $g; Ad = $s.Ad; Aciklama = $s.Ac; Yollar = $y; Yontem = 'steam'; Boyut = $b; Kilit = $steamAcik } }
    }
    $cop = 0; Get-ChildItem 'C:\$Recycle.Bin' -Force -Directory | ForEach-Object { $cop += [Tara]::DirSize($_.FullName) }
    if ($cop -gt 20MB) { [pscustomobject]@{ Tur = 'oge'; Grup = $g; Ad = 'Geri Dönüşüm Kutusu'; Aciklama = 'Boşaltılırsa içindekiler geri alınamaz.'; Yollar = @('RECYCLE'); Yontem = 'recycle'; Boyut = $cop; Kilit = $null } }
}

$Bolumler['Programlar ve oyunlar'] = {
    $sonuc = New-Object System.Collections.ArrayList
    # Steam oyunları
    $steam = ((Get-ItemProperty HKCU:\Software\Valve\Steam).SteamPath) -replace '/', '\'
    if ($steam -and (Test-Path $steam)) {
        $libs = @($steam) + @(Select-String -Path (Join-Path $steam 'steamapps\libraryfolders.vdf') -Pattern '"path"\s+"(.+?)"' | ForEach-Object { $_.Matches[0].Groups[1].Value -replace '\\\\', '\' }) | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() } | Sort-Object -Unique
        foreach ($lib in $libs) {
            foreach ($acf in (Get-ChildItem (Join-Path $lib 'steamapps') -Filter 'appmanifest_*.acf' -File)) {
                $t = Get-Content -LiteralPath $acf.FullName -Raw
                $al = { param($k) if ($t -match ('"' + $k + '"\s+"([^"]*)"')) { $Matches[1] } }
                $id = & $al 'appid'; if ($id -eq '228980') { continue }
                $son = & $al 'LastPlayed'
                $sonT = if ($son -and [long]$son -gt 0) { ([DateTimeOffset]::FromUnixTimeSeconds([long]$son)).LocalDateTime.ToString('dd.MM.yyyy') } else { 'hiç oynanmamış' }
                $konum = Join-Path $lib ('steamapps\common\' + (& $al 'installdir'))
                $b = [long](& $al 'SizeOnDisk'); if ($b -le 0) { $b = [Tara]::DirSize($konum) }
                [void]$sonuc.Add([pscustomobject]@{ Tur = 'program'; Ad = (& $al 'name'); Boyut = $b; Kaynak = 'Steam'; Tarih = "Son oynama: $sonT"; Konum = $konum; Kaldir = "steam://uninstall/$id" })
            }
        }
    }
    # Epic oyunları
    Get-ChildItem 'C:\ProgramData\Epic\EpicGamesLauncher\Data\Manifests' -Filter '*.item' -File | ForEach-Object {
        $j = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
        [void]$sonuc.Add([pscustomobject]@{ Tur = 'program'; Ad = $j.DisplayName; Boyut = [long]$j.InstallSize; Kaynak = 'Epic Games'; Tarih = ''; Konum = $j.InstallLocation; Kaldir = 'epic' })
    }
    # Kurulu programlar (Ayarlar > Uygulamalar listesi)
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $gorulen = @{}
    foreach ($e in (Get-ItemProperty $keys)) {
        if (-not $e.DisplayName -or -not $e.UninstallString -or $e.SystemComponent -eq 1 -or $e.ParentKeyName) { continue }
        if ($e.UninstallString -match 'steam://|steam\.exe.*uninstall') { continue }
        if ($gorulen[$e.DisplayName]) { continue }; $gorulen[$e.DisplayName] = 1
        $b = if ($e.EstimatedSize) { [long]$e.EstimatedSize * 1KB } elseif ($e.InstallLocation -and $e.InstallLocation.Length -gt 4 -and (Test-Path $e.InstallLocation)) { [Tara]::DirSize($e.InstallLocation) } else { 0 }
        if ($b -lt 100MB) { continue }
        $tarih = if ($e.InstallDate -match '^\d{8}$') { 'Kurulum: ' + $e.InstallDate.Substring(6, 2) + '.' + $e.InstallDate.Substring(4, 2) + '.' + $e.InstallDate.Substring(0, 4) } else { '' }
        [void]$sonuc.Add([pscustomobject]@{ Tur = 'program'; Ad = $e.DisplayName; Boyut = $b; Kaynak = 'Program'; Tarih = $tarih; Konum = $e.InstallLocation; Kaldir = $e.UninstallString })
    }
    $sonuc
}

# ---------- Silme yardımcıları ----------
function Test-Korunan($p) {
    foreach ($k in $Korunan) { if ($p -like "$k*") { return $true } }
    if ($p -match '\\\.ssh(\\|$)') { return $true }
    if ($KorunanDesen -and $p -match $KorunanDesen) { return $true }
    return $false
}
function Write-Kayit($msg) { Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $msg) -Encoding UTF8 }
function Format-GB($bytes) { if ($bytes -ge 1GB) { "{0:N2} GB" -f ($bytes / 1GB) } else { "{0:N0} MB" -f ($bytes / 1MB) } }
function Sil-Kalici($paths) { foreach ($p in @($paths)) { if (-not (Test-Korunan $p)) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue } } }
function Sil-Icerik($paths) { foreach ($p in @($paths)) { if (-not (Test-Korunan $p)) { if (Test-Path -LiteralPath $p -PathType Leaf) { Remove-Item -LiteralPath $p -Force } else { Get-ChildItem -LiteralPath $p -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue } } } }
function Sil-CopKutusu($paths) {
    foreach ($p in @($paths)) {
        if (Test-Korunan $p) { continue }
        if (Test-Path -LiteralPath $p -PathType Container) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($p, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        elseif (Test-Path -LiteralPath $p) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p, 'OnlyErrorDialogs', 'SendToRecycleBin') }
    }
}
# Steam klasörü korunduğu için yalnızca bilinen artık klasörlerin içi silinir
function Sil-SteamArtik($paths) { foreach ($p in @($paths)) { if ($p -match '\\steamapps\\(downloading|temp|shadercache)$') { Get-ChildItem -LiteralPath $p -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue } } }

# ---------- Bellek ----------
$Kapatilmaz = '^(System|Registry|Memory Compression|MsMpEng|dwm|csrss|lsass|svchost|explorer|wininit|winlogon|services|claude|Idle|smss|fontdrvhost)$'
function Get-Bellek {
    $all = Get-CimInstance Win32_Process
    $byId = @{}; foreach ($p in $all) { $byId[[int]$p.ProcessId] = $p }
    foreach ($gp in (Get-Process | Sort-Object PagedMemorySize64 -Descending | Select-Object -First 20)) {
        $w = $byId[[int]$gp.Id]
        $cmd = ([string]$w.CommandLine -replace '\s+', ' '); if ($cmd.Length -gt 140) { $cmd = $cmd.Substring(0, 140) + '…' }
        $sahip = ''; $id = [int]$w.ParentProcessId
        for ($i = 0; $i -lt 12; $i++) { $pp = $byId[$id]; if (-not $pp) { break }; if ($pp.Name -eq 'claude.exe') { $sahip = 'Claude oturumu'; break }; $id = [int]$pp.ParentProcessId }
        [pscustomobject]@{ Ad = $gp.Name; Id = $gp.Id; GB = [math]::Round($gp.PagedMemorySize64 / 1GB, 2); Sahip = $sahip; Komut = $cmd }
    }
}
function Get-Durum {
    $c = Get-PSDrive C
    $pf = Get-CimInstance Win32_PageFileUsage | Select-Object -First 1
    $os = Get-CimInstance Win32_OperatingSystem
    [pscustomobject]@{ BosGB = $c.Free / 1GB; ToplamGB = ($c.Used + $c.Free) / 1GB; SayfaGB = $pf.AllocatedBaseSize / 1024; Commit = ($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1MB; Ram = $os.TotalVisibleMemorySize / 1MB; BosRam = $os.FreePhysicalMemory / 1MB }
}

# Liste sıralayıcı: alt öğenin Tag'i varsa (boyut, PID gibi sayılar) ona, yoksa yazıya göre sıralar
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @"
using System;
using System.Collections;
using System.Windows.Forms;
public class LvSirala : IComparer {
    public int Sutun; public bool Artan;
    public LvSirala(int sutun, bool artan) { Sutun = sutun; Artan = artan; }
    static object Anahtar(ListViewItem it, int c) {
        if (c >= it.SubItems.Count) return "";
        var s = it.SubItems[c];
        return s.Tag ?? (object)(s.Text ?? "");
    }
    public int Compare(object a, object b) {
        object x = Anahtar((ListViewItem)a, Sutun), y = Anahtar((ListViewItem)b, Sutun);
        int r = (!(x is string) && x is IComparable && y != null && x.GetType() == y.GetType())
            ? ((IComparable)x).CompareTo(y)
            : string.Compare(x.ToString(), y.ToString(), StringComparison.CurrentCultureIgnoreCase);
        return Artan ? r : -r;
    }
}
"@

# ================= Arayüz =================
$font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$bold = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Temizlik Aracı' + $(if ($IsAdmin) { ' (Yönetici)' } else { '' })
$form.Size = New-Object System.Drawing.Size(1100, 760); $form.StartPosition = 'CenterScreen'; $form.Font = $font
$form.MinimumSize = New-Object System.Drawing.Size(820, 560)

$ust = New-Object System.Windows.Forms.Panel; $ust.Dock = 'Top'; $ust.Height = 86; $ust.Padding = New-Object System.Windows.Forms.Padding(12, 12, 12, 30)
$lblDisk = New-Object System.Windows.Forms.Label; $lblDisk.Font = $bold; $lblDisk.AutoSize = $true; $lblDisk.Location = New-Object System.Drawing.Point(12, 10)
$lblBellek = New-Object System.Windows.Forms.Label; $lblBellek.AutoSize = $true; $lblBellek.Location = New-Object System.Drawing.Point(12, 38)
$lblUyari = New-Object System.Windows.Forms.Label; $lblUyari.AutoSize = $true; $lblUyari.Location = New-Object System.Drawing.Point(12, 60); $lblUyari.ForeColor = [System.Drawing.Color]::DarkOrange
$btnYenile = New-Object System.Windows.Forms.Button; $btnYenile.Text = 'Yeniden tara'; $btnYenile.Width = 130; $btnYenile.Dock = 'Right'
$btnAdmin = New-Object System.Windows.Forms.Button; $btnAdmin.Text = 'Yönetici olarak aç'; $btnAdmin.Width = 150; $btnAdmin.Dock = 'Right'; $btnAdmin.Visible = -not $IsAdmin
$ara = New-Object System.Windows.Forms.Panel; $ara.Width = 8; $ara.Dock = 'Right'
$ust.Controls.AddRange(@($lblDisk, $lblBellek, $lblUyari, $btnAdmin, $ara, $btnYenile))

$tabs = New-Object System.Windows.Forms.TabControl; $tabs.Dock = 'Fill'
$tabDisk = New-Object System.Windows.Forms.TabPage; $tabDisk.Text = 'Disk temizliği'
$tabProg = New-Object System.Windows.Forms.TabPage; $tabProg.Text = 'Programlar ve oyunlar'
$tabMem = New-Object System.Windows.Forms.TabPage; $tabMem.Text = 'Bellek'
$tabGuncel = New-Object System.Windows.Forms.TabPage; $tabGuncel.Text = 'Güncellemeler'
$tabGuv = New-Object System.Windows.Forms.TabPage; $tabGuv.Text = 'Güvenlik'
$tabs.TabPages.AddRange(@($tabDisk, $tabProg, $tabMem, $tabGuncel, $tabGuv))

# Arama şeridi: yazılan metin tüm listeleri süzer
$araSerit = New-Object System.Windows.Forms.Panel; $araSerit.Dock = 'Top'; $araSerit.Height = 34
$lblAra = New-Object System.Windows.Forms.Label; $lblAra.Text = 'Listelerde ara:'; $lblAra.AutoSize = $true; $lblAra.Location = New-Object System.Drawing.Point(12, 9)
$txtAra = New-Object System.Windows.Forms.TextBox; $txtAra.Width = 300; $txtAra.Location = New-Object System.Drawing.Point(112, 5)
$lblAraSonuc = New-Object System.Windows.Forms.Label; $lblAraSonuc.AutoSize = $true; $lblAraSonuc.Location = New-Object System.Drawing.Point(424, 9); $lblAraSonuc.ForeColor = [System.Drawing.Color]::DimGray
$lblAraSonuc.Text = 'Ada, yola, nota göre süzer. Sütun başlığına tıklayınca sıralanır.'
$araSerit.Controls.AddRange(@($lblAra, $txtAra, $lblAraSonuc))

function New-Liste($cols, $check) {
    $lv = New-Object System.Windows.Forms.ListView
    $lv.View = 'Details'; $lv.CheckBoxes = $check; $lv.FullRowSelect = $true; $lv.Dock = 'Fill'; $lv.ShowItemToolTips = $true; $lv.HideSelection = $false
    foreach ($c in $cols) { [void]$lv.Columns.Add($c[0], $c[1], $(if ($c[2]) { 'Right' } else { 'Left' })) }
    return $lv
}
function New-Alt { $p = New-Object System.Windows.Forms.Panel; $p.Dock = 'Bottom'; $p.Height = 50; $p.Padding = New-Object System.Windows.Forms.Padding(8); return $p }
function New-Dugme($t, $dock) { $b = New-Object System.Windows.Forms.Button; $b.Text = $t; $b.Width = 180; $b.Dock = $dock; return $b }

# Disk sekmesi
$lvDisk = New-Liste @(@('Öğe', 380), @('Boyut', 90, 1), @('Nereye', 115), @('Açıklama / durum', 470)) $true
$altDisk = New-Alt
$lblSecili = New-Object System.Windows.Forms.Label; $lblSecili.AutoSize = $true; $lblSecili.Location = New-Object System.Drawing.Point(10, 16)
$btnTemizle = New-Dugme 'Seçilenleri temizle' 'Right'
$altDisk.Controls.AddRange(@($lblSecili, $btnTemizle))
$tabDisk.Controls.Add($lvDisk); $tabDisk.Controls.Add($altDisk)

# Programlar sekmesi
$lvProg = New-Liste @(@('Program / oyun', 330), @('Boyut', 90, 1), @('Kaynak', 90), @('Son kullanım / kurulum', 170), @('Konum', 380)) $false
$lvProg.MultiSelect = $false
$altProg = New-Alt
$lblProg = New-Object System.Windows.Forms.Label; $lblProg.AutoSize = $true; $lblProg.Location = New-Object System.Drawing.Point(10, 16); $lblProg.Text = 'Bir satır seç ve "Kaldır"a bas. Kaldırma, programın kendi kaldırıcısıyla yapılır.'
$btnKaldir = New-Dugme 'Seçileni kaldır' 'Right'
$btnKonum = New-Dugme 'Klasörünü aç' 'Right'
$ara2 = New-Object System.Windows.Forms.Panel; $ara2.Width = 8; $ara2.Dock = 'Right'
$altProg.Controls.AddRange(@($lblProg, $btnKonum, $ara2, $btnKaldir))
$tabProg.Controls.Add($lvProg); $tabProg.Controls.Add($altProg)

# Bellek sekmesi
$lvMem = New-Liste @(@('Program', 170), @('PID', 70, 1), @('Bellek', 80, 1), @('Başlatan', 120), @('Komut', 560)) $true
$altMem = New-Alt
$btnDocker = New-Dugme 'Docker + WSL durdur' 'Left'
$btnKapat = New-Dugme 'Seçilenleri kapat' 'Right'
$altMem.Controls.AddRange(@($btnDocker, $btnKapat))
$tabMem.Controls.Add($lvMem); $tabMem.Controls.Add($altMem)

# Güncellemeler sekmesi
$lvGuncel = New-Liste @(@('Program', 300), @('Kurulu', 110), @('Yeni', 110), @('Not', 330), @('Kimlik (winget)', 240)) $true
[void]$lvGuncel.Groups.Add('guv', 'Güvenlik güncellemeleri — önce bunları kur')
[void]$lvGuncel.Groups.Add('diger', 'Diğer güncellemeler')
[void]$lvGuncel.Groups.Add('yok', 'Yoksayılanlar (hatırlatılmaz)')
$altGuncel = New-Alt
$lblGuncel = New-Object System.Windows.Forms.Label; $lblGuncel.AutoSize = $true; $lblGuncel.Location = New-Object System.Drawing.Point(10, 16); $lblGuncel.Text = 'Denetlenmedi.'
$btnGuncelle = New-Dugme 'Seçilenleri güncelle' 'Right'
$btnDenetle = New-Dugme 'Yeniden denetle' 'Right'; $btnDenetle.Width = 140
$btnYoksay = New-Dugme 'Satırı yoksay / geri al' 'Right'
$ara3 = New-Object System.Windows.Forms.Panel; $ara3.Width = 8; $ara3.Dock = 'Right'
$ara4 = New-Object System.Windows.Forms.Panel; $ara4.Width = 8; $ara4.Dock = 'Right'
$altGuncel.Controls.AddRange(@($lblGuncel, $btnYoksay, $ara3, $btnDenetle, $ara4, $btnGuncelle))
$tabGuncel.Controls.Add($lvGuncel); $tabGuncel.Controls.Add($altGuncel)

# Güvenlik sekmesi
$lvGuv = New-Liste @(@('Kontrol', 230), @('Durum', 300), @('Açıklama', 560)) $false
$altGuv = New-Alt
$lblGuv = New-Object System.Windows.Forms.Label; $lblGuv.AutoSize = $true; $lblGuv.Location = New-Object System.Drawing.Point(10, 16); $lblGuv.Text = 'Denetlenmedi.'
$btnTamTara = New-Dugme 'Tam tarama' 'Right'; $btnTamTara.Width = 130
$btnHizliTara = New-Dugme 'Hızlı tarama' 'Right'; $btnHizliTara.Width = 130
$btnTanim = New-Dugme 'Tanımları güncelle' 'Right'; $btnTanim.Width = 160
$btnGuvYenile = New-Dugme 'Yenile' 'Right'; $btnGuvYenile.Width = 100
$araG = @(1..3 | ForEach-Object { $p = New-Object System.Windows.Forms.Panel; $p.Width = 8; $p.Dock = 'Right'; $p })
$altGuv.Controls.AddRange(@($lblGuv, $btnGuvYenile, $araG[0], $btnTanim, $araG[1], $btnHizliTara, $araG[2], $btnTamTara))
$tabGuv.Controls.Add($lvGuv); $tabGuv.Controls.Add($altGuv)

# Listelere isim (arama için) ve varsayılan sıralama
$lvDisk.Name = 'disk'; $lvProg.Name = 'prog'; $lvMem.Name = 'mem'; $lvGuncel.Name = 'guncel'
function Isaretle-Baslik($lv) {
    $srt = $lv.ListViewItemSorter
    foreach ($c in $lv.Columns) { $c.Text = $c.Text -replace ' [▲▼]$', '' }
    $lv.Columns[$srt.Sutun].Text += $(if ($srt.Artan) { ' ▲' } else { ' ▼' })
}
function Ekle-Siralama($lv, $sutun, $artan) {
    $lv.ListViewItemSorter = [LvSirala]::new($sutun, $artan)
    $lv.Add_ColumnClick({ param($s, $e)
        $srt = $s.ListViewItemSorter
        if ($srt.Sutun -eq $e.Column) { $srt.Artan = -not $srt.Artan } else { $srt.Sutun = $e.Column; $srt.Artan = ($e.Column -eq 0) }
        Isaretle-Baslik $s; $s.Sort()
    })
    Isaretle-Baslik $lv
}
Ekle-Siralama $lvDisk 1 $false; Ekle-Siralama $lvProg 1 $false; Ekle-Siralama $lvMem 2 $false; Ekle-Siralama $lvGuncel 0 $true

$durumBar = New-Object System.Windows.Forms.StatusStrip
$durumYazi = New-Object System.Windows.Forms.ToolStripStatusLabel; $durumYazi.Text = 'Hazır'
[void]$durumBar.Items.Add($durumYazi)
$form.Controls.Add($tabs); $form.Controls.Add($araSerit); $form.Controls.Add($ust); $form.Controls.Add($durumBar)

function Set-Durum($t) { $durumYazi.Text = $t }

function Guncelle-Ust {
    $d = Get-Durum
    $lblDisk.Text = "C: boş {0:N1} GB / {1:N0} GB" -f $d.BosGB, $d.ToplamGB
    $lblDisk.ForeColor = if ($d.BosGB -lt 15) { [System.Drawing.Color]::Firebrick } else { [System.Drawing.SystemColors]::ControlText }
    $lblBellek.Text = "Bellek: programlar {0:N1} GB istiyor (RAM {1:N1} GB, boş {2:N1} GB)   ·   Sayfa dosyası: {3:N1} GB" -f $d.Commit, $d.Ram, $d.BosRam, $d.SayfaGB
    $uy = @()
    if ($script:GuvKotu -gt 0) { $uy += "✖ Güvenlik: $($script:GuvKotu) sorun var — tıkla, Güvenlik sekmesi açılsın." }
    if ($d.Commit -gt ($d.Ram * 1.3)) { $uy += 'RAM yetmiyor; fazlası sayfa dosyasına gidiyor ve diskten yer yiyor.' }
    if ($d.SayfaGB -gt 18) { $uy += 'Sayfa dosyası büyümüş: bellek boşalınca yeniden başlatmak 10 GB+ geri kazandırır.' }
    if ($script:GuvSayi -gt 0) { $uy += "⚠ $($script:GuvSayi) güvenlik güncellemesi bekliyor (toplam $($script:GuncelSayi)) — tıkla, Güncellemeler sekmesi açılsın." }
    elseif ($script:GuncelSayi -gt 0) { $uy += "$($script:GuncelSayi) program güncellemesi var — tıkla, Güncellemeler sekmesi açılsın." }
    $lblUyari.Text = ($uy -join '  ')
    $lblUyari.ForeColor = if ($script:GuvSayi -gt 0 -or $script:GuvKotu -gt 0) { [System.Drawing.Color]::Firebrick } else { [System.Drawing.Color]::DarkOrange }
    $lblUyari.Cursor = if ($script:GuncelSayi -gt 0 -or $script:GuvKotu -gt 0) { 'Hand' } else { 'Default' }
}

function Guncelle-Secili {
    $t = 0; foreach ($it in $lvDisk.CheckedItems) { $t += $it.Tag.Boyut }
    $lblSecili.Text = "Seçili: {0} öğe, {1}" -f $lvDisk.CheckedItems.Count, (Format-GB $t)
}

# ---------- Arama: eşleşmeyen satırlar listeden çıkarılıp saklanır, arama değişince geri konur ----------
$AranirListeler = @($lvDisk, $lvProg, $lvMem, $lvGuncel)
$script:Gizli = @{}; foreach ($lv in $AranirListeler) { $script:Gizli[$lv.Name] = New-Object System.Collections.ArrayList }
function Test-Eslesme($it) {
    $q = $txtAra.Text.Trim(); if (-not $q) { return $true }
    foreach ($s in $it.SubItems) { if ([string]$s.Text -and $s.Text.IndexOf($q, [StringComparison]::CurrentCultureIgnoreCase) -ge 0) { return $true } }
    return ([string]$it.ToolTipText -and $it.ToolTipText.IndexOf($q, [StringComparison]::CurrentCultureIgnoreCase) -ge 0)
}
# Yeni eklenen satır aramaya uymuyorsa hemen gizle
function Suz-Satir($lv, $it) {
    if (Test-Eslesme $it) { return }
    $grp = $it.Group; $lv.Items.Remove($it); [void]$script:Gizli[$lv.Name].Add(@($it, $grp))
}
function Sifirla-Gizli($lv) { $script:Gizli[$lv.Name].Clear() }
function Uygula-Arama {
    $toplam = 0
    foreach ($lv in $AranirListeler) {
        $lv.BeginUpdate()
        $g = $script:Gizli[$lv.Name]
        foreach ($c in @($g)) { [void]$lv.Items.Add($c[0]); if ($c[1]) { $c[0].Group = $c[1] } }
        $g.Clear()
        foreach ($it in @($lv.Items)) { Suz-Satir $lv $it }
        $toplam += $g.Count
        $lv.EndUpdate()
    }
    $lblAraSonuc.Text = if ($txtAra.Text.Trim()) { "$toplam satır gizlendi (gizlenenler temizlenmez/güncellenmez)." } else { 'Ada, yola, nota göre süzer. Sütun başlığına tıklayınca sıralanır.' }
    Guncelle-Secili
}

function Ekle-Oge($o) {
    $grp = $lvDisk.Groups[$o.Grup]
    if (-not $grp) { $grp = $lvDisk.Groups.Add($o.Grup, $o.Grup) }
    $nereye = switch ($o.Yontem) { 'cop' { 'Geri Dönüşüm' } default { 'Kalıcı silinir' } }
    $it = New-Object System.Windows.Forms.ListViewItem($o.Ad)
    [void]$it.SubItems.Add((Format-GB $o.Boyut)); [void]$it.SubItems.Add($nereye)
    $it.SubItems[1].Tag = [long]$o.Boyut
    if ($o.Kilit) { [void]$it.SubItems.Add("KİLİTLİ — $($o.Kilit)"); $it.ForeColor = [System.Drawing.Color]::Gray } else { [void]$it.SubItems.Add($o.Aciklama) }
    $it.ToolTipText = ($o.Yollar -join "`n")
    $it.Tag = $o; $it.Group = $grp
    [void]$lvDisk.Items.Add($it)   # sıralamayı ListViewItemSorter yapar
    Suz-Satir $lvDisk $it
}

function Ekle-Program($p) {
    $it = New-Object System.Windows.Forms.ListViewItem($p.Ad)
    [void]$it.SubItems.Add((Format-GB $p.Boyut)); [void]$it.SubItems.Add($p.Kaynak); [void]$it.SubItems.Add($p.Tarih); [void]$it.SubItems.Add([string]$p.Konum)
    $it.SubItems[1].Tag = [long]$p.Boyut
    $it.Tag = $p
    [void]$lvProg.Items.Add($it)
    Suz-Satir $lvProg $it
}

function Doldur-Bellek {
    $lvMem.BeginUpdate(); $lvMem.Items.Clear(); Sifirla-Gizli $lvMem
    foreach ($r in (Get-Bellek)) {
        $it = New-Object System.Windows.Forms.ListViewItem($r.Ad)
        [void]$it.SubItems.Add([string]$r.Id); [void]$it.SubItems.Add(("{0:N2} GB" -f $r.GB)); [void]$it.SubItems.Add($r.Sahip); [void]$it.SubItems.Add($r.Komut)
        $it.SubItems[1].Tag = [int]$r.Id; $it.SubItems[2].Tag = [double]$r.GB
        $it.Tag = $r
        if ($r.Ad -match $Kapatilmaz) { $it.ForeColor = [System.Drawing.Color]::Gray; $it.ToolTipText = 'Windows veya Claude süreci; buradan kapatılmaz' }
        [void]$lvMem.Items.Add($it)
        Suz-Satir $lvMem $it
    }
    $lvMem.EndUpdate()
}

# ---------- Arka plan taraması ----------
$script:Havuz = $null; $script:Isler = @(); $script:Baslangic = $null
$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 250
# Üstteki disk/bellek bilgisini 5 saniyede bir tazele
$ustTimer = New-Object System.Windows.Forms.Timer; $ustTimer.Interval = 5000
$ustTimer.Add_Tick({ Guncelle-Ust })
$ustTimer.Start()

$OnbellekDosyasi = Join-Path $LogDir 'son-tarama.xml'
$GrupSirasi = 'Önbellek ve geçici dosyalar', 'Geliştirme ve projeler', 'Uygulama ve indirme artıkları', 'Büyük ve eski dosyalar'

function Temizle-Listeler {
    $lvDisk.Items.Clear(); $lvDisk.Groups.Clear(); $lvProg.Items.Clear(); Sifirla-Gizli $lvDisk; Sifirla-Gizli $lvProg
    foreach ($gname in $GrupSirasi) { [void]$lvDisk.Groups.Add($gname, $gname) }
}
function Goster-Sonuclar($sonuclar, $secimler) {
    $lvDisk.BeginUpdate(); $lvProg.BeginUpdate()
    Temizle-Listeler
    foreach ($r in $sonuclar) { if ($r.Tur -eq 'oge') { Ekle-Oge $r } elseif ($r.Tur -eq 'program') { Ekle-Program $r } }
    if ($secimler) { foreach ($it in $lvDisk.Items) { if ($secimler -contains $it.Tag.Ad -and -not $it.Tag.Kilit) { $it.Checked = $true } } }
    $lvDisk.EndUpdate(); $lvProg.EndUpdate()
    Guncelle-Secili
}

function Basla-Tarama([switch]$OncekiniGoster) {
    if ($script:Havuz) { foreach ($j in $script:Isler) { $j.PS.Stop(); $j.PS.Dispose() }; $script:Havuz.Close() }
    $script:Yeni = New-Object System.Collections.ArrayList
    # Önceki taramanın sonucu varsa hemen göster; yenisi arka planda hazırlanıp bitince yerine konur
    $script:Canli = $true
    if ($OncekiniGoster -and (Test-Path $OnbellekDosyasi)) {
        $eski = Import-Clixml $OnbellekDosyasi
        if ($eski) { Goster-Sonuclar $eski $null; $script:Canli = $false; $script:EskiTarih = (Get-Item $OnbellekDosyasi).LastWriteTime }
    }
    if ($script:Canli) { Temizle-Listeler; Guncelle-Secili }
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($v in @(@('Home_', $Home_), @('Temp', $Temp), @('ProjeKlasorleri', $ProjeKlasorleri), @('Korunan', $Korunan), @('KorunanDesen', $KorunanDesen), @('IsAdmin', $IsAdmin), @('ErrorActionPreference', 'SilentlyContinue'))) {
        $iss.Variables.Add((New-Object System.Management.Automation.Runspaces.SessionStateVariableEntry($v[0], $v[1], $null)))
    }
    $script:Havuz = [runspacefactory]::CreateRunspacePool(1, 8, $iss, $Host); $script:Havuz.Open()
    $script:Isler = @()
    foreach ($ad in $Bolumler.Keys) {
        $ps = [powershell]::Create(); $ps.RunspacePool = $script:Havuz
        [void]$ps.AddScript($Yardimcilar + "`n" + $Bolumler[$ad].ToString())
        $giris = New-Object 'System.Management.Automation.PSDataCollection[psobject]'; $giris.Complete()
        $cikis = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        $script:Isler += [pscustomobject]@{ Ad = $ad; PS = $ps; Cikis = $cikis; H = $ps.BeginInvoke($giris, $cikis); Okunan = 0; Bitti = $false }
    }
    $script:Baslangic = Get-Date
    $btnYenile.Enabled = $false; $btnTemizle.Enabled = $false; $btnTemizle.Text = 'Tarama sürüyor…'
    $timer.Start()
}

$timer.Add_Tick({
    $kalan = @(); $yeniGeldi = $false
    foreach ($j in $script:Isler) {
        if ($j.Bitti) { continue }
        while ($j.Okunan -lt $j.Cikis.Count) {
            $r = $j.Cikis[$j.Okunan]; $j.Okunan++
            [void]$script:Yeni.Add($r)
            if ($script:Canli) {
                if (-not $yeniGeldi) { $lvDisk.BeginUpdate(); $lvProg.BeginUpdate(); $yeniGeldi = $true }
                if ($r.Tur -eq 'oge') { Ekle-Oge $r } elseif ($r.Tur -eq 'program') { Ekle-Program $r }
            }
        }
        if ($j.H.IsCompleted -and $j.Okunan -ge $j.Cikis.Count) { $j.Bitti = $true; $j.PS.Dispose() } else { $kalan += $j.Ad }
    }
    if ($yeniGeldi) { $lvDisk.EndUpdate(); $lvProg.EndUpdate() }
    $sn = [int]((Get-Date) - $script:Baslangic).TotalSeconds
    if ($kalan.Count -eq 0) {
        $timer.Stop(); $btnYenile.Enabled = $true; $btnTemizle.Enabled = $true; $btnTemizle.Text = 'Seçilenleri temizle'
        if (-not $script:Canli) {
            $secim = @($lvDisk.CheckedItems | ForEach-Object { $_.Tag.Ad })
            Goster-Sonuclar $script:Yeni $secim
        }
        $script:Yeni | Export-Clixml -Path $OnbellekDosyasi -Depth 3
        Set-Durum ("Tarama bitti ({0} sn): {1} öğe, {2} program/oyun." -f $sn, $lvDisk.Items.Count, $lvProg.Items.Count)
        $script:Havuz.Close(); $script:Havuz = $null
    } else {
        $on = if ($script:Canli) { 'Bulunanlar geldikçe ekleniyor.' } else { "Önceki tarama ($($script:EskiTarih.ToString('dd.MM HH:mm'))) gösteriliyor, güncelleniyor; temizlik bitince açılır." }
        Set-Durum ("Taranıyor ({0} sn)… {1} Bekleyen: {2}" -f $sn, $on, ($kalan -join ', '))
    }
})

# ---------- Güncellemeler (winget) ----------
$GuncelOnbellek = Join-Path $LogDir 'son-guncelleme.xml'
$YoksayDosyasi  = Join-Path $LogDir 'guncelleme-yoksay.txt'
$GuncelSonuc    = Join-Path $LogDir 'guncelleme-sonuc.txt'
$GuncelBetik    = Join-Path $LogDir 'guncelleme-calistir.ps1'
$script:GuncelSayi = 0; $script:GuvSayi = 0; $script:GuncelListe = @(); $script:GPS = $null; $script:GH = $null
# Açık bulunduğunda kod çalıştırma riski taşıyan bileşenler: çalışma ortamları, dil araçları, sürücüler, tarayıcılar, arşivleyiciler
$GuvenlikDesen = '^(Git\.Git|OpenJS\.NodeJS.*|Microsoft\.DotNet\..*|Microsoft\.WindowsAppRuntime.*|Python\.Python\..*|Python\.Launcher|Microsoft\.VCRedist\..*|Microsoft\.msodbcsql.*|Microsoft\.SQLServer\..*|PostgreSQL\..*|Oracle\.MySQL.*|MongoDB\..*|Docker\.DockerDesktop|Google\.Chrome.*|Mozilla\.Firefox.*|Opera\.Opera.*|Microsoft\.Edge.*|RARLab\.WinRAR|7zip\.7zip|VideoLAN\.VLC|Adobe\..*|Oracle\.Java.*|EclipseAdoptium\..*|Microsoft\.OpenJDK\..*|Notepad\+\+\.Notepad\+\+|Zoom\.Zoom|PuTTY\.PuTTY|WinSCP\.WinSCP|ShiningLight\.OpenSSL.*|GitHub\.cli|Microsoft\.PowerShell)$'

# Arka planda çalışır: winget tablosunu başlık sütun konumlarına göre ayrıştırır
$GuncelDenetim = {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $raw = & winget upgrade --accept-source-agreements --disable-interactivity 2>$null
    $lines = @(foreach ($l in $raw) { $s = [string]$l; $i = $s.LastIndexOf("`r"); if ($i -ge 0) { $s = $s.Substring($i + 1) }; $s })
    $sep = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^-{10,}\s*$') { $sep = $i; break } }
    if ($sep -lt 1) { return }
    $h = $lines[$sep - 1]
    $starts = @(0); for ($i = 1; $i -lt $h.Length; $i++) { if ($h[$i] -ne ' ' -and $h[$i - 1] -eq ' ') { $starts += $i } }
    for ($i = $sep + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if (-not $l.Trim() -or $l -match '^\d+ (upgrade|package|yükseltme|paket|güncelleştirme)') { break }
        $f = @(for ($k = 0; $k -lt $starts.Count; $k++) {
            $a = $starts[$k]; if ($a -ge $l.Length) { ''; continue }
            $b = if ($k + 1 -lt $starts.Count) { [math]::Min($starts[$k + 1], $l.Length) } else { $l.Length }
            $l.Substring($a, $b - $a).Trim()
        })
        if ($f.Count -ge 4 -and $f[1] -and $f[1] -notmatch '\s') { [pscustomobject]@{ Ad = $f[0]; Id = $f[1]; Kurulu = $f[2]; Yeni = $f[3] } }
    }
}

function Get-Yoksay { if (Test-Path $YoksayDosyasi) { @(Get-Content $YoksayDosyasi -Encoding UTF8 | Where-Object { $_.Trim() }) } else { @() } }
function Get-GuncelNot($id) {
    switch -regex ($id) {
        '^Git\.Git$'                         { 'Git Bash kullanan Claude oturumları boştayken güncelle'; break }
        '^OpenJS\.NodeJS'                    { 'node çalıştıran oturumlar/sunucular boştayken güncelle'; break }
        '^Docker\.'                          { 'Docker kapanıp yeniden açılır'; break }
        '\.DesktopRuntime\.6$|\.DotNet\..*\.6$' { '.NET 6 desteği bitti; kullanan yoksa kaldır'; break }
        '^Microsoft\.VisualStudio\.'         { 'Büyük indirme, uzun sürer'; break }
        '^JetBrains\.'                       { 'Ana sürüm atlayabilir; lisansı kontrol et'; break }
        '^(ElectronicArts|EpicGames|Ubisoft|Valve)\.' { 'Oyun başlatıcısı kapanır'; break }
        '^Python\.Python\.'                  { 'Aynı ana sürüm; sanal ortamlar etkilenmez'; break }
        default                              { '' }
    }
}

function Goster-Guncel($liste) {
    $script:GuncelListe = @($liste)
    $yok = Get-Yoksay
    $g = 0; $n = 0
    $lvGuncel.BeginUpdate(); $lvGuncel.Items.Clear(); Sifirla-Gizli $lvGuncel
    foreach ($p in $script:GuncelListe) {
        $it = New-Object System.Windows.Forms.ListViewItem([string]$p.Ad)
        [void]$it.SubItems.Add([string]$p.Kurulu); [void]$it.SubItems.Add([string]$p.Yeni); [void]$it.SubItems.Add((Get-GuncelNot $p.Id)); [void]$it.SubItems.Add([string]$p.Id)
        $it.Tag = $p
        if ($yok -contains $p.Id) { $it.Group = $lvGuncel.Groups['yok']; $it.ForeColor = [System.Drawing.Color]::Gray }
        elseif ($p.Id -match $GuvenlikDesen) { $it.Group = $lvGuncel.Groups['guv']; $it.Checked = $true; $g++ }
        else { $it.Group = $lvGuncel.Groups['diger']; $n++ }
        [void]$lvGuncel.Items.Add($it)
        Suz-Satir $lvGuncel $it
    }
    $lvGuncel.EndUpdate()
    $script:GuvSayi = $g; $script:GuncelSayi = $g + $n
    $tabGuncel.Text = if ($script:GuncelSayi -gt 0) { "Güncellemeler ($($script:GuncelSayi))" } else { 'Güncellemeler' }
    $zaman = if ($script:GuncelTarih) { $script:GuncelTarih.ToString('dd.MM HH:mm') } else { '?' }
    $lblGuncel.Text = if ($script:GuncelSayi -eq 0) { "Her şey güncel (son denetim $zaman)." } else { "$g güvenlik, $n diğer güncelleme (son denetim $zaman). Güvenlikler işaretli geldi." }
    Guncelle-Ust
}

$gTimer = New-Object System.Windows.Forms.Timer; $gTimer.Interval = 500
function Basla-GuncelDenetim {
    if ($script:GPS) { return }
    $script:GPS = [powershell]::Create(); [void]$script:GPS.AddScript($GuncelDenetim.ToString())
    $script:GH = $script:GPS.BeginInvoke()
    $btnDenetle.Enabled = $false; $btnDenetle.Text = 'Denetleniyor…'
    if ($script:GuncelListe.Count -eq 0) { $lblGuncel.Text = 'winget ile güncellemeler denetleniyor…' }
    $gTimer.Start()
}
$gTimer.Add_Tick({
    if (-not $script:GH -or -not $script:GH.IsCompleted) { return }
    $gTimer.Stop()
    $liste = @(); $hata = $null
    try { $liste = @($script:GPS.EndInvoke($script:GH)) } catch { $hata = $_.Exception.Message }
    $script:GPS.Dispose(); $script:GPS = $null; $script:GH = $null
    $btnDenetle.Enabled = $true; $btnDenetle.Text = 'Yeniden denetle'
    if ($hata) { $lblGuncel.Text = "Denetlenemedi: $hata"; return }
    $script:GuncelTarih = Get-Date
    [pscustomobject]@{ Tarih = $script:GuncelTarih; Liste = $liste } | Export-Clixml -Path $GuncelOnbellek -Depth 3
    Goster-Guncel $liste
})

# Kurulum yönetici penceresinde çalışır; sonucu dosyaya yazar, araç dosyayı izler
$uTimer = New-Object System.Windows.Forms.Timer; $uTimer.Interval = 2000
$uTimer.Add_Tick({
    if (-not (Test-Path $GuncelSonuc)) { return }
    $sat = @(Get-Content $GuncelSonuc -Encoding UTF8)
    $biten = @($sat | Where-Object { $_ -match "`t" })
    if ($sat -notcontains 'BITTI') { $btnGuncelle.Text = "Güncelleniyor ($($biten.Count)/$($script:UToplam))…"; return }
    $uTimer.Stop()
    $btnGuncelle.Enabled = $true; $btnGuncelle.Text = 'Seçilenleri güncelle'
    $ok = @($biten | Where-Object { $_ -match "`tOK" }); $kotu = @($biten | Where-Object { $_ -notmatch "`tOK" })
    foreach ($b in $biten) { Write-Kayit ("Güncelleme: " + ($b -replace "`t", ' — ')) }
    $msg = "Güncellendi: $($ok.Count)`nBaşarısız: $($kotu.Count)"
    if ($kotu.Count) { $msg += "`n`n" + (($kotu | ForEach-Object { ' • ' + ($_ -replace "`t", ' — ') }) -join "`n") + "`n`nBaşarısız olanlar genelde program o an açık olduğu için kurulamaz; kapatıp yeniden dene." }
    if ($sat -match 'yeniden başlatma') { $msg += "`n`nBazı güncellemeler yeniden başlatmadan sonra tamamlanır." }
    [System.Windows.Forms.MessageBox]::Show($msg, 'Güncellemeler', 'OK', 'Information') | Out-Null
    Basla-GuncelDenetim
})

# ---------- Genel arka plan işleri (güvenlik denetimi, taramalar) ----------
$script:ArkaIsler = New-Object System.Collections.ArrayList
$arkaTimer = New-Object System.Windows.Forms.Timer; $arkaTimer.Interval = 500
# $kod arka planda çalışır; bitince $bitince ($sonuc, $hata) ile arayüz iş parçacığında çağrılır
function Basla-Arka($kod, $bitince) {
    $ps = [powershell]::Create(); [void]$ps.AddScript($kod.ToString())
    [void]$script:ArkaIsler.Add([pscustomobject]@{ PS = $ps; H = $ps.BeginInvoke(); Bitince = $bitince })
    $arkaTimer.Start()
}
$arkaTimer.Add_Tick({
    foreach ($j in @($script:ArkaIsler)) {
        if (-not $j.H.IsCompleted) { continue }
        $script:ArkaIsler.Remove($j)
        $sonuc = $null; $hata = $null
        try { $sonuc = @($j.PS.EndInvoke($j.H)); if ($j.PS.HadErrors -and $sonuc.Count -eq 0) { $hata = [string]($j.PS.Streams.Error | Select-Object -First 1) } } catch { $hata = $_.Exception.Message }
        $j.PS.Dispose()
        & $j.Bitince $sonuc $hata
    }
    if ($script:ArkaIsler.Count -eq 0) { $arkaTimer.Stop() }
})

# ---------- Güvenlik ----------
$script:GuvKotu = 0; $script:GuvUyari = 0; $script:TaramaSuruyor = $false
# Her satır: Kontrol, Durum, Açıklama, Seviye (ok / uyari / kotu / bilgi). Yönetici değilken de çalışır.
$GuvDenetim = {
    function Satir($k, $d, $a, $s) { [pscustomobject]@{ Kontrol = $k; Durum = $d; Aciklama = $a; Seviye = $s } }
    function Gun($t) { if (-not $t -or $t.Year -lt 2000) { return $null }; [int]((Get-Date) - $t).TotalDays }
    $m = $null; try { $m = Get-MpComputerStatus -ErrorAction Stop } catch {}
    if (-not $m) {
        Satir 'Microsoft Defender' 'Okunamadı' 'Başka bir antivirüs kurulu olabilir ya da Defender kapalı. Windows Güvenliği uygulamasından kontrol et.' 'uyari'
    } else {
        Satir 'Gerçek zamanlı koruma' $(if ($m.RealTimeProtectionEnabled) { 'Açık' } else { 'KAPALI' }) 'Dosyalar açılırken ve indirilirken virüs taraması yapar.' $(if ($m.RealTimeProtectionEnabled) { 'ok' } else { 'kotu' })
        Satir 'Davranış izleme' $(if ($m.BehaviorMonitorEnabled) { 'Açık' } else { 'KAPALI' }) 'İmzası olmayan zararlıları davranışından yakalar.' $(if ($m.BehaviorMonitorEnabled) { 'ok' } else { 'kotu' })
        Satir 'Kurcalama koruması' $(if ($m.IsTamperProtected) { 'Açık' } else { 'Kapalı' }) 'Zararlı yazılımların Defender''ı kapatmasını engeller.' $(if ($m.IsTamperProtected) { 'ok' } else { 'uyari' })
        $g = Gun $m.AntivirusSignatureLastUpdated
        Satir 'Virüs tanımları' $(if ($null -ne $g) { '{0:dd.MM.yyyy HH:mm} ({1} gün önce)' -f $m.AntivirusSignatureLastUpdated, $g } else { 'Bilinmiyor' }) 'Yeni virüsleri tanımak için her gün güncellenir.' $(if ($null -ne $g -and $g -le 3) { 'ok' } else { 'uyari' })
        $g = Gun $m.QuickScanEndTime
        Satir 'Son hızlı tarama' $(if ($null -ne $g) { '{0:dd.MM.yyyy HH:mm} ({1} gün önce)' -f $m.QuickScanEndTime, $g } else { 'Hiç yapılmamış' }) 'Windows normalde kendisi düzenli yapar.' $(if ($null -ne $g -and $g -le 14) { 'ok' } else { 'uyari' })
        $g = Gun $m.FullScanEndTime
        Satir 'Son tam tarama' $(if ($null -ne $g) { '{0:dd.MM.yyyy HH:mm} ({1} gün önce)' -f $m.FullScanEndTime, $g } else { 'Hiç yapılmamış' }) 'Bütün diski tarar; ayda bir yapmak iyi olur (1-2 saat sürer).' $(if ($null -ne $g -and $g -le 60) { 'ok' } else { 'uyari' })
        $tehdit = @(Get-MpThreat -ErrorAction SilentlyContinue)
        if ($tehdit.Count -eq 0) { Satir 'Bulunan tehditler' 'Yok' 'Defender geçmişinde hiç tehdit kaydı yok.' 'ok' }
        else {
            $aktif = @($tehdit | Where-Object { $_.IsActive -or $_.DidThreatExecute })
            Satir 'Bulunan tehditler' ("{0} kayıt{1}" -f $tehdit.Count, $(if ($aktif.Count) { ", $($aktif.Count) tanesi etkin/çalışmış" } else { ', hepsi temizlenmiş' })) (($tehdit | Select-Object -First 4 | ForEach-Object ThreatName) -join ', ') $(if ($aktif.Count) { 'kotu' } else { 'uyari' })
        }
        $p = $null; try { $p = Get-MpPreference -ErrorAction Stop } catch {}
        if ($p) {
            Satir 'İstenmeyen yazılım (PUA) engeli' $(if ($p.PUAProtection -eq 1) { 'Açık' } else { 'Kapalı' }) 'Reklam yazılımı ve gereksiz araç çubuklarını engeller.' $(if ($p.PUAProtection -eq 1) { 'ok' } else { 'uyari' })
            $ist = @(@($p.ExclusionPath) + @($p.ExclusionProcess) | Where-Object { $_ })
            if ($ist | Where-Object { $_ -like 'N/A*' }) { Satir 'Defender istisnaları' 'Görmek için yönetici gerekli' 'Zararlılar kendini buraya ekleyebilir. Üstteki "Yönetici olarak aç" ile görünür.' 'bilgi' }
            elseif ($ist.Count -eq 0) { Satir 'Defender istisnaları' 'Yok' 'Taramadan hariç tutulan klasör veya program yok.' 'ok' }
            else {
                $supheli = @($ist | Where-Object { $_ -match '\\(Temp|AppData\\Roaming|Users\\Public|ProgramData)(\\|$)|^[A-Z]:\\?$' })
                Satir 'Defender istisnaları' ("{0} istisna{1}" -f $ist.Count, $(if ($supheli.Count) { ", $($supheli.Count) şüpheli" } else { '' })) ($ist -join '; ') $(if ($supheli.Count) { 'kotu' } else { 'bilgi' })
            }
        }
    }
    try {
        $fw = @(Get-NetFirewallProfile -ErrorAction Stop)
        $kapali = @($fw | Where-Object { -not $_.Enabled } | ForEach-Object Name)
        Satir 'Güvenlik duvarı' $(if ($kapali.Count) { 'KAPALI: ' + ($kapali -join ', ') } else { 'Üç profilde de açık' }) 'İnternetten gelen izinsiz bağlantıları engeller.' $(if ($kapali.Count) { 'kotu' } else { 'ok' })
    } catch {}
    $uac = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA
    Satir 'Kullanıcı Hesabı Denetimi (UAC)' $(if ($uac -eq 0) { 'KAPALI' } else { 'Açık' }) 'Programların izinsiz yönetici yetkisi almasını engeller.' $(if ($uac -eq 0) { 'kotu' } else { 'ok' })
    $is = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    if ($is.ProxyEnable -eq 1 -or $is.AutoConfigURL) { Satir 'Proxy' ("Açık: {0}{1}" -f $is.ProxyServer, $is.AutoConfigURL) 'Tanımadığın bir proxy varsa internet trafiğin izleniyor olabilir.' 'uyari' }
    else { Satir 'Proxy' 'Yok' 'İnternet doğrudan bağlanıyor.' 'ok' }
    $hosts = @(Get-Content "$env:windir\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*[^#\s]' })
    $hostsYabanci = @($hosts | Where-Object { $_ -notmatch '(docker\.internal|localhost)' })
    Satir 'hosts dosyası' $(if ($hosts.Count) { "$($hosts.Count) kayıt" } else { 'Boş' }) $(if ($hostsYabanci.Count) { 'Elle eklenmemiş bir kayıt varsa kontrol et: ' + (($hostsYabanci | Select-Object -First 3) -join '; ') } else { 'Site adreslerini yönlendiren kayıt yok (Docker kayıtları normal).' }) $(if ($hostsYabanci.Count) { 'bilgi' } else { 'ok' })
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { Satir 'Windows Update' 'Yeniden başlatma bekliyor' 'Güncellemelerin tamamlanması için bilgisayarı yeniden başlat.' 'uyari' }
}

function Goster-Guvenlik($satirlar) {
    $kotu = 0; $uyari = 0
    $lvGuv.BeginUpdate(); $lvGuv.Items.Clear()
    foreach ($r in $satirlar) {
        $on = switch ($r.Seviye) { 'ok' { '✔ ' } 'uyari' { '⚠ ' } 'kotu' { '✖ ' } default { '• ' } }
        $it = New-Object System.Windows.Forms.ListViewItem([string]$r.Kontrol)
        [void]$it.SubItems.Add($on + [string]$r.Durum); [void]$it.SubItems.Add([string]$r.Aciklama)
        $it.UseItemStyleForSubItems = $false
        $it.SubItems[1].ForeColor = switch ($r.Seviye) { 'ok' { [System.Drawing.Color]::ForestGreen } 'uyari' { [System.Drawing.Color]::DarkOrange } 'kotu' { [System.Drawing.Color]::Firebrick } default { [System.Drawing.SystemColors]::ControlText } }
        $it.ToolTipText = [string]$r.Aciklama
        if ($r.Seviye -eq 'kotu') { $kotu++ } elseif ($r.Seviye -eq 'uyari') { $uyari++ }
        [void]$lvGuv.Items.Add($it)
    }
    $lvGuv.EndUpdate()
    $script:GuvKotu = $kotu; $script:GuvUyari = $uyari
    $tabGuv.Text = if ($kotu) { "Güvenlik (✖ $kotu)" } elseif ($uyari) { "Güvenlik (⚠ $uyari)" } else { 'Güvenlik' }
    $lblGuv.Text = if ($script:TaramaSuruyor) { $lblGuv.Text } elseif ($kotu) { "$kotu sorun, $uyari uyarı var. Kırmızı satırlara bak." } elseif ($uyari) { "Sorun yok, $uyari uyarı var." } else { 'Her şey yolunda.' }
    Guncelle-Ust
}
function Basla-GuvDenetim {
    $btnGuvYenile.Enabled = $false
    Basla-Arka $GuvDenetim { param($s, $h) $btnGuvYenile.Enabled = $true; if ($h) { $lblGuv.Text = "Denetlenemedi: $h" } else { Goster-Guvenlik $s } }
}
function Basla-DefenderIsi($ad, $kod, $sure) {
    if ($script:TaramaSuruyor) { [System.Windows.Forms.MessageBox]::Show('Bir Defender işlemi zaten sürüyor.', 'Güvenlik') | Out-Null; return }
    $script:TaramaSuruyor = $true
    foreach ($b in $btnHizliTara, $btnTamTara, $btnTanim) { $b.Enabled = $false }
    $lblGuv.Text = "$ad sürüyor ($sure). Araç açık kalabilir; bilgisayar biraz yavaşlayabilir."
    Write-Kayit "$ad başlatıldı"
    $script:DefenderIsAdi = $ad
    Basla-Arka $kod { param($s, $h)
        $script:TaramaSuruyor = $false
        foreach ($b in $btnHizliTara, $btnTamTara, $btnTanim) { $b.Enabled = $true }
        $ad = $script:DefenderIsAdi
        if ($h) { $lblGuv.Text = "$ad tamamlanamadı: $h"; Write-Kayit "$ad hata: $h" }
        else {
            $n = if ($s) { [int]$s[-1] } else { 0 }
            Write-Kayit "$ad bitti (tehdit kaydı: $n)"
            $lblGuv.Text = "$ad bitti."
            if ($ad -like '*tarama*') { [System.Windows.Forms.MessageBox]::Show($(if ($n) { "$ad bitti. Defender geçmişinde $n tehdit kaydı var; listeye bak." } else { "$ad bitti. Tehdit bulunmadı." }), 'Güvenlik', 'OK', $(if ($n) { 'Warning' } else { 'Information' })) | Out-Null }
        }
        Basla-GuvDenetim
    }
}

# ---------- Olaylar ----------
$txtAra.Add_TextChanged({ Uygula-Arama })
$txtAra.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { $txtAra.Clear() } })
$btnGuvYenile.Add_Click({ Basla-GuvDenetim })
$btnHizliTara.Add_Click({ Basla-DefenderIsi 'Hızlı tarama' { Start-MpScan -ScanType QuickScan -ErrorAction Stop; @(Get-MpThreatDetection).Count } 'genelde 5-15 dakika' })
$btnTamTara.Add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('Tam tarama bütün diski tarar ve 1-2 saat sürebilir. Bu sırada bilgisayar yavaşlayabilir. Başlatılsın mı?', 'Tam tarama', 'YesNo', 'Question') -ne 'Yes') { return }
    Basla-DefenderIsi 'Tam tarama' { Start-MpScan -ScanType FullScan -ErrorAction Stop; @(Get-MpThreatDetection).Count } '1-2 saat'
})
$btnTanim.Add_Click({ Basla-DefenderIsi 'Tanım güncellemesi' { Update-MpSignature -ErrorAction Stop; 0 } '1-2 dakika' })
$lblUyari.Add_Click({ if ($script:GuvKotu -gt 0) { $tabs.SelectedTab = $tabGuv } elseif ($script:GuncelSayi -gt 0) { $tabs.SelectedTab = $tabGuncel } })
$btnDenetle.Add_Click({ Basla-GuncelDenetim })

$btnYoksay.Add_Click({
    if ($lvGuncel.SelectedItems.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('Önce satırın üstüne tıklayıp seç (kutuyu değil, yazıyı).', 'Yoksay') | Out-Null; return }
    $yok = [System.Collections.ArrayList]@(Get-Yoksay)
    foreach ($it in $lvGuncel.SelectedItems) { $id = $it.Tag.Id; if ($yok -contains $id) { $yok.Remove($id) } else { [void]$yok.Add($id) } }
    Set-Content -Path $YoksayDosyasi -Value $yok -Encoding UTF8
    Goster-Guncel $script:GuncelListe
})

$btnGuncelle.Add_Click({
    $secili = @($lvGuncel.CheckedItems | ForEach-Object { $_.Tag })
    if ($secili.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('Önce güncellenecek programları işaretle.', 'Güncellemeler') | Out-Null; return }
    $uyar = @()
    if ($secili.Id -contains 'Git.Git') { $c = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$env:ProgramFiles\Git\*" }).Count; if ($c) { $uyar += " • Git: $c Git Bash işlemi açık (Claude oturumları). Kurulum başarısız olabilir ya da oturumların işi kesilebilir." } }
    if (@($secili.Id) -match '^OpenJS\.NodeJS') { $c = @(Get-Process node -ErrorAction SilentlyContinue).Count; if ($c) { $uyar += " • Node.js: $c node işlemi açık; güncelleme sırasında kesilebilir." } }
    $satir = @(foreach ($p in $secili) { " • $($p.Ad)  $($p.Kurulu) → $($p.Yeni)" })
    if ($satir.Count -gt 25) { $satir = @($satir[0..24]) + " … ve $($satir.Count - 25) program daha" }
    $msg = "Şunlar güncellenecek:`n`n$($satir -join "`n")`n`nYönetici onayı (UAC) istenecek. Kurulum sırasında ilgili programlar kapanıp açılabilir."
    if ($uyar) { $msg += "`n`nDikkat:`n" + ($uyar -join "`n") }
    $msg += "`n`nDevam edilsin mi?"
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'Onay', 'YesNo', $(if ($uyar) { 'Warning' } else { 'Question' })) -ne 'Yes') { return }
    $idler = "'" + ((@($secili.Id) | ForEach-Object { $_ -replace "'", "''" }) -join "','") + "'"
    $betik = @"
`$sonuc = '$GuncelSonuc'
'BASLA' | Out-File `$sonuc -Encoding utf8
foreach (`$id in @($idler)) {
    `$o = winget upgrade --id `$id --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Out-String
    `$k = `$LASTEXITCODE
    `$d = switch (`$k) { 0 { 'OK' } 3010 { 'OK (yeniden başlatma gerekli)' } -1978335189 { 'OK (zaten güncel)' } -1978335212 { 'HATA (paket bulunamadı)' } -1978335226 { 'HATA (kurulum başarısız; program açık olabilir)' } default { "HATA (kod `$k)" } }
    "`$id`t`$d" | Out-File `$sonuc -Append -Encoding utf8
}
'BITTI' | Out-File `$sonuc -Append -Encoding utf8
"@
    Set-Content -Path $GuncelBetik -Value $betik -Encoding UTF8
    Remove-Item $GuncelSonuc -Force -ErrorAction SilentlyContinue
    try { Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$GuncelBetik`"" -ErrorAction Stop }
    catch { [System.Windows.Forms.MessageBox]::Show('Yönetici onayı verilmedi; güncelleme yapılmadı.', 'Güncellemeler') | Out-Null; return }
    Write-Kayit ("Güncelleme başlatıldı: " + (@($secili.Id) -join ', '))
    $script:UToplam = $secili.Count
    $btnGuncelle.Enabled = $false; $btnGuncelle.Text = "Güncelleniyor (0/$($secili.Count))…"
    $uTimer.Start()
})
$lvDisk.Add_ItemCheck({ param($s, $e)
    $o = $lvDisk.Items[$e.Index].Tag
    if ($o.Kilit -and $e.NewValue -eq 'Checked') { $e.NewValue = 'Unchecked'; [System.Windows.Forms.MessageBox]::Show("Bu öğe şu an temizlenemez:`n$($o.Kilit)", 'Kilitli', 'OK', 'Information') | Out-Null }
})
$lvDisk.Add_ItemChecked({ Guncelle-Secili })

$btnTemizle.Add_Click({
    $secili = @($lvDisk.CheckedItems | ForEach-Object { $_.Tag })
    if ($secili.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('Önce listeden öğe işaretle.', 'Temizlik') | Out-Null; return }
    $t = 0; $satir = @(foreach ($o in $secili) { $t += $o.Boyut; " • $($o.Ad)  ($(Format-GB $o.Boyut))" })
    if ($satir.Count -gt 25) { $satir = @($satir[0..24]) + " … ve $($satir.Count - 25) öğe daha" }
    $msg = "Şunlar temizlenecek:`n`n$($satir -join "`n")`n`nToplam: $(Format-GB $t)`n`nDevam edilsin mi?"
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'Onay', 'YesNo', 'Warning') -ne 'Yes') { return }
    $once = (Get-PSDrive C).Free
    $form.Cursor = 'WaitCursor'
    foreach ($o in $secili) {
        Set-Durum "Temizleniyor: $($o.Ad)"; [System.Windows.Forms.Application]::DoEvents()
        # Son anda tekrar kontrol: Unity projeyi açtıysa dokunma
        if ($o.Ad -like 'Unity:*') {
            $proj = Split-Path $o.Yollar[0] -Parent
            if (Test-Path (Join-Path $proj 'Temp\UnityLockfile')) { Write-Kayit ("Atlandı (Unity açık): {0}" -f $o.Ad); continue }
        }
        switch ($o.Yontem) {
            'cop'     { Sil-CopKutusu $o.Yollar }
            'recycle' { Clear-RecycleBin -DriveLetter C -Force -Confirm:$false -ErrorAction SilentlyContinue }
            'icerik'  { Sil-Icerik $o.Yollar }
            'steam'   { Sil-SteamArtik $o.Yollar }
            'wu'      { Stop-Service wuauserv, bits -Force; Sil-Icerik $o.Yollar; Start-Service bits, wuauserv }
            default   { Sil-Kalici $o.Yollar }
        }
        Write-Kayit ("{0} — {1} — {2}" -f $o.Ad, (Format-GB $o.Boyut), $o.Yontem)
    }
    $form.Cursor = 'Default'
    $acilan = ((Get-PSDrive C).Free - $once)
    Write-Kayit ("Diskte açılan yer: {0}" -f (Format-GB $acilan))
    $not = if ($secili | Where-Object Yontem -eq 'cop') { "`n`nGeri Dönüşüm'e gidenler, kutu boşalana kadar yer tutmaya devam eder." } else { '' }
    [System.Windows.Forms.MessageBox]::Show(("Bitti. Diskte {0} yer açıldı.{1}" -f (Format-GB ([math]::Max(0, $acilan))), $not), 'Temizlik') | Out-Null
    Guncelle-Ust; Basla-Tarama
})

$btnKaldir.Add_Click({
    if ($lvProg.SelectedItems.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('Önce listeden bir program ya da oyun seç.', 'Kaldır') | Out-Null; return }
    $p = $lvProg.SelectedItems[0].Tag
    $msg = "$($p.Ad) ($(Format-GB $p.Boyut)) kaldırılsın mı?`n`nProgramın kendi kaldırıcısı açılacak; oradaki adımları sen tamamlayacaksın."
    if ($p.Kaldir -eq 'epic') { $msg = "$($p.Ad) Epic Games'ten kaldırılır. Epic Games Launcher açılacak: Kütüphane > oyunun ⋯ menüsü > Kaldır." }
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'Kaldır', 'YesNo', 'Question') -ne 'Yes') { return }
    Write-Kayit ("Kaldırma başlatıldı: {0} ({1})" -f $p.Ad, (Format-GB $p.Boyut))
    if ($p.Kaldir -eq 'epic') { Start-Process 'com.epicgames.launcher://store/library' }
    elseif ($p.Kaldir -like 'steam://*') { Start-Process $p.Kaldir }
    else { Start-Process cmd.exe -ArgumentList '/c', $p.Kaldir -WindowStyle Hidden }
    Set-Durum "Kaldırıcı açıldı: $($p.Ad). Bitince 'Yeniden tara'ya bas."
})
$btnKonum.Add_Click({
    if ($lvProg.SelectedItems.Count -eq 0) { return }
    $k = $lvProg.SelectedItems[0].Tag.Konum
    if ($k -and (Test-Path $k)) { Start-Process explorer.exe $k } else { [System.Windows.Forms.MessageBox]::Show('Bu programın klasörü bilinmiyor.', 'Konum') | Out-Null }
})

$btnKapat.Add_Click({
    $secili = @($lvMem.CheckedItems | ForEach-Object { $_.Tag } | Where-Object { $_.Ad -notmatch $Kapatilmaz })
    if ($secili.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('Önce kapatılacak programı işaretle.', 'Bellek') | Out-Null; return }
    $satir = foreach ($r in $secili) { " • $($r.Ad) (PID $($r.Id), $($r.GB) GB) $($r.Sahip)" }
    $msg = "Şunlar ve alt süreçleri kapatılacak:`n`n$($satir -join "`n")`n`nKaydedilmemiş işler ve yarım kalan işlemler (video üretimi, eğitim vb.) kaybolur. Devam edilsin mi?"
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'Onay', 'YesNo', 'Warning') -ne 'Yes') { return }
    foreach ($r in $secili) { & taskkill.exe /PID $r.Id /T /F | Out-Null; Write-Kayit ("Kapatıldı: {0} (PID {1}, {2} GB)" -f $r.Ad, $r.Id, $r.GB) }
    Start-Sleep -Seconds 2
    Guncelle-Ust; Doldur-Bellek
})

$btnDocker.Add_Click({
    if ([System.Windows.Forms.MessageBox]::Show("Docker Desktop ve WSL durdurulacak. Docker'ı kullanan testler/servisler kapanır. Diski silinmez. Devam?", 'Onay', 'YesNo', 'Question') -ne 'Yes') { return }
    Set-Durum 'Docker durduruluyor…'; $form.Cursor = 'WaitCursor'; [System.Windows.Forms.Application]::DoEvents()
    $dk = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
    if (Test-Path $dk) { & $dk desktop stop 2>&1 | Out-Null }
    & wsl.exe --shutdown 2>&1 | Out-Null
    $form.Cursor = 'Default'
    Write-Kayit 'Docker + WSL durduruldu'
    Guncelle-Ust; Doldur-Bellek; Set-Durum 'Docker ve WSL durduruldu.'
})

$btnAdmin.Add_Click({
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $form.Close()
})

$btnYenile.Add_Click({ Guncelle-Ust; Doldur-Bellek; Basla-Tarama })
$form.Add_Shown({
    $form.Activate(); Guncelle-Ust; Basla-Tarama -OncekiniGoster; Doldur-Bellek
    # Son güncelleme denetimini hemen göster, yenisini arka planda başlat
    if (Test-Path $GuncelOnbellek) { try { $eskiG = Import-Clixml $GuncelOnbellek; $script:GuncelTarih = $eskiG.Tarih; Goster-Guncel @($eskiG.Liste) } catch {} }
    Basla-GuncelDenetim
    Basla-GuvDenetim
    if ($Sekme) { $hedef = $tabs.TabPages | Where-Object { $_.Text -like "$Sekme*" } | Select-Object -First 1; if ($hedef) { $tabs.SelectedTab = $hedef } }
})
$form.Add_FormClosing({ param($s, $e)
    if ($script:TaramaSuruyor -and [System.Windows.Forms.MessageBox]::Show("$($script:DefenderIsAdi) sürüyor. Araç kapanınca tarama Defender'da devam eder ama sonucu burada görmezsin. Kapatılsın mı?", 'Kapat', 'YesNo', 'Question') -ne 'Yes') { $e.Cancel = $true; return }
    $timer.Stop(); $gTimer.Stop(); $uTimer.Stop(); $arkaTimer.Stop()
    foreach ($j in @($script:ArkaIsler)) { try { $j.PS.Stop(); $j.PS.Dispose() } catch {} }
    if ($script:Havuz) { foreach ($j in $script:Isler) { $j.PS.Stop() }; $script:Havuz.Close() }
    if ($script:GPS) { try { $script:GPS.Stop(); $script:GPS.Dispose() } catch {} }
})
[void]$form.ShowDialog()
