# SetupBar

**[Türkçe](#türkçe) · [English](#english)** · [setupbar.com](https://setupbar.com)

---

## Türkçe

SetupBar, MacBook'u harici monitörle (özellikle KVM anahtarıyla) kullananlar için yazılmış bir menü çubuğu uygulaması. Fare kaydırma, ses, ekran ve pil ayarlarını tek yerde toplar. Hızlı kontroller menü çubuğundaki panelde, ayrıntılar (pil telemetrisi, güç akışı, geçmiş grafikleri, uygulama bazında ses) uygulama penceresindedir.

Ücretsiz ve açık kaynaklıdır. Hazır derlenmiş sürümü [setupbar.com](https://setupbar.com) adresinden indirebilirsiniz.

### Neler yapar

| Alan | Özellikler |
|---|---|
| Fare | Yumuşak kaydırma; kaydırma yönünü yalnızca farede ters çevirme (trackpad'e dokunmaz) |
| Ses | Çıkış cihazı seçimi, ses ve sessiz; HDMI/DisplayPort çıkışında sesi macOS ayarlar (monitörün kendi sesi sabit kalır), istenirse DDC ile monitörün sesi |
| Ekran | MacBook ekran parlaklığı, DDC ile parlaklık/kontrast/ses, giriş kaynağı değiştirme, HiDPI çözünürlükler, parlaklık tuşları |
| Pil | macOS'un şarj sınırı (%80–100), deşarj (adaptör takılıyken pilden çalışma), kalibrasyon, sağlık ve döngü sayısı, kapak kapalıyken uyanık kalma |
| KVM | Monitör bağlandığında ses çıkışını, parlaklığı ve çözünürlüğü kendiliğinden uygular |

Arayüz Türkçe ve İngilizcedir; varsayılan olarak macOS'un dil tercihini izler.

### Gereksinimler

- macOS 26 veya üstü
- Apple silikonlu Mac önerilir (sürümler `arm64` için derlenir)
- Derlemek için Xcode 26 veya üstü

### İzinler

- **Erişilebilirlik:** ilk açılışta istenir; fare kaydırma ve medya/parlaklık tuşları için.
- **Ses Kaydı:** HDMI/DisplayPort çıkışında sesi ilk kez değiştirdiğinizde istenir. Sistem sesi SetupBar'dan geçirilerek kısılır; kayıt yapılmaz.
- **Yönetici parolası:** yalnızca pil yardımcısını kurarken veya kaldırırken (aşağıya bakın).

### Pil yardımcısı nasıl çalışır

Deşarj, kalibrasyon ve kapak kapalıyken uyanık kalma, güç adaptörünü SMC üzerinden açıp kapatmayı gerektirir; bunu yalnızca root yapabilir. Bu yüzden SetupBar küçük bir yardımcı servisle gelir (`Sources/KVMHubHelper`):

- Uygulama içinden, macOS'un yönetici parolası sorulduktan sonra kurulur ve aynı yerden kaldırılır. Kurulunca `/Library/PrivilegedHelperTools/com.midzero.kvmhub.helper` konumunda bir LaunchDaemon olarak çalışır.
- Uygulamayla XPC üzerinden konuşur ve yalnızca birkaç dar iş yapar: adaptörü kapatıp açmak, uykuyu engellemek. Pili hiçbir zaman %10'un altına indirmez.
- Adaptörü Mac uykuya geçerken, yardımcı kapanırken ve hedefe ulaşınca geri açar. Uyku engeli uygulamaya bağlıdır: uygulama kapanır ya da çökerse kalkar. Pil %10'a düşerse kapak kapalı uyanık kalma kendiliğinden kapanır.
- Bağlanan istemcinin kod imzasını denetler. Sertifikayla imzalanmış bir yardımcı yalnızca **aynı sertifikayla** imzalanmış SetupBar'ı kabul eder. Resmi sürümler geliştiricinin sertifikasına kilitlidir; imzasız ya da ad-hoc imzalı bir uygulama onlara bağlanamaz.

### Kaynaktan derleme

```bash
git clone <bu depo> && cd <klasör>
./build.sh             # build/SetupBar.app
./build.sh --install   # /Applications'a kopyalar ve açar
```

`swift build -c release` yalnızca derler; `build.sh` ise uygulama paketini oluşturup imzalar. İmza şu sırayla seçilir:

1. **Kendi sertifikanız (önerilen):** `SETUPBAR_SIGN_IDENTITY="Apple Development: Ad Soyad (XXXXXXXXXX)" ./build.sh`. Xcode'un ücretsiz geliştirme sertifikası ya da kendinden imzalı bir kod imzalama sertifikası olur; anahtar zinciriniz arama listesinde değilse `SETUPBAR_SIGN_KEYCHAIN` ile yolunu verin. İzinler yeniden derlemelerde korunur, pil yardımcısı yalnızca sizin sertifikanızla imzalı uygulamayı kabul eder.
2. **Geliştiricinin sertifikası:** resmi sürümler için, `.signing/` klasöründe (depoda yoktur).
3. **Ad-hoc imza:** ikisi de yoksa. Uygulama çalışır, ama macOS her derlemeden sonra Erişilebilirlik ve Ses Kaydı izinlerini yeniden ister. Ad-hoc imza bu uygulamayı başka bir programdan ayırt edemediği için pil yardımcısı varsayılan olarak hiçbir istemciyi kabul etmez. Yine de kullanmak isterseniz kabul edeceği istemciyi derleme sırasında belirtin:

   ```bash
   SETUPBAR_HELPER_REQUIREMENT='identifier "com.midzero.kvmhub"' ./build.sh
   ```

   Bu durumda kendini bu kimlikle imzalayan her yerel program yardımcıyı kullanabilir (deşarj, uyku engeli). Mümkünse 1. yolu seçin. Bu ayar yalnızca ad-hoc yardımcıda geçerlidir; sertifikalı bir yardımcı onu yok sayar.

Kendi derlemeniz ile resmi sürüm arasında geçiş yaptığınızda yardımcıyı uygulamadan yeniden kurun. Kendi derlemeleriniz güncellemeleri kendiliğinden denetlemez (Ayarlar → Genel'den açılabilir); güncelleme beslemesi resmi sürümü sunar.

`tools/make_dmg.sh` sürükle-bırak DMG'si üretir. Sparkle anahtarı yoksa yalnızca `build/SetupBar-<sürüm>-<derleme>.dmg` dosyasını yazar; web sitesine ve güncelleme beslemesine dokunmaz.

### Bilinmesi gerekenler

- macOS 26'da eski SMC şarj anahtarları (CHTE/CH0B/CH0C) yok. SetupBar, Sistem Ayarları'ndaki şarj sınırını kullanır; bu yüzden sınır %80'in altına inemez.
- Kaydırma, ses veya tuşları yöneten başka uygulamalarla aynı anda çalıştırmayın; olaylar iki kez işlenir.
- Arayüz metinleri kodda Türkçe yazılır, İngilizceleri `tools/l10n/en.py` içindedir. Metin ekledikten sonra `./tools/l10n/generate.sh` çalıştırın. Ayrıntılar [CONTRIBUTING.md](CONTRIBUTING.md) dosyasında.
- Kaynak kodundaki hedef adları (`KVMHub`, `com.midzero.kvmhub`) uygulamanın eski adından kalmadır; değiştirmek izinleri ve yardımcı kurulumlarını bozacağı için korunur.

### Lisans

GPL-3.0; bkz. [LICENSE.txt](LICENSE.txt). "SetupBar" adı ve simgesi bu lisansa dahil değildir, çatallar farklı bir ad ve simge kullanmalıdır ([NOTICE](NOTICE)). Güvenlik açıklarını [SECURITY.md](SECURITY.md) dosyasındaki yoldan bildirin.

---

## English

SetupBar is a menu bar app for people who use a MacBook with an external monitor, especially through a KVM switch. It brings mouse scrolling, sound, display and battery controls together in one place: quick controls live in the menu bar panel, details (battery telemetry, power flow, history charts, per-app volume) in the app window.

It's free and open source. A ready-made build is available at [setupbar.com](https://setupbar.com).

### What it does

| Area | Features |
|---|---|
| Mouse | Smooth scrolling; reverse the scroll direction for the mouse only (the trackpad is untouched) |
| Sound | Output device picker, volume and mute; on HDMI/DisplayPort outputs macOS controls the volume (the monitor's own level stays put), or the monitor's volume over DDC |
| Display | Built-in display brightness, DDC brightness/contrast/volume, input source switching, HiDPI resolutions, brightness keys |
| Battery | macOS's own charge limit (80–100%), discharge (run from the battery while plugged in), calibration, health and cycle count, staying awake with the lid closed |
| KVM | Applies your sound output, brightness and resolution when a monitor connects |

The interface is in English and Turkish and follows your macOS language by default.

### Requirements

- macOS 26 or later
- An Apple silicon Mac is recommended (releases are built for `arm64`)
- Xcode 26 or later to build

### Permissions

- **Accessibility:** asked on first launch, for mouse scrolling and the media/brightness keys.
- **Audio Recording:** asked the first time you change the volume of an HDMI/DisplayPort output. System audio passes through SetupBar so it can be turned down; nothing is recorded.
- **Administrator password:** only to install or remove the battery helper (see below).

### How the battery helper works

Discharge, calibration and lid-closed awake mode need to switch the power adapter on and off through the SMC, which only root can do. SetupBar therefore comes with a small helper (`Sources/KVMHubHelper`):

- You install and remove it from inside the app, after macOS asks for an administrator password. It then runs as a LaunchDaemon at `/Library/PrivilegedHelperTools/com.midzero.kvmhub.helper`.
- It talks to the app over XPC and does only a few narrow things: turn the adapter off and on, and block sleep. It never discharges below 10%.
- It turns the adapter back on when the Mac goes to sleep, when the helper stops and when the target is reached. The sleep block is tied to the app: it ends if the app quits or crashes. Lid-closed awake mode turns itself off when the battery reaches 10%.
- It checks the code signature of every client. A certificate-signed helper accepts only a SetupBar signed with **the same certificate**. Official releases are locked to the maintainer's certificate; unsigned or ad-hoc signed apps can't connect to them.

### Building from source

```bash
git clone <this repository> && cd <folder>
./build.sh             # build/SetupBar.app
./build.sh --install   # copies it to /Applications and opens it
```

`swift build -c release` only compiles; `build.sh` assembles and signs the app bundle. It picks the signature in this order:

1. **Your own certificate (recommended):** `SETUPBAR_SIGN_IDENTITY="Apple Development: Your Name (XXXXXXXXXX)" ./build.sh`. Xcode's free development certificate works, and so does a self-signed code-signing certificate; if its keychain isn't in your search list, pass its path in `SETUPBAR_SIGN_KEYCHAIN`. Permissions survive rebuilds, and the battery helper accepts only an app signed with your certificate.
2. **The maintainer's certificate:** for official releases, in `.signing/` (not in the repository).
3. **Ad-hoc:** when neither is there. The app works, but macOS asks for Accessibility and Audio Recording again after every rebuild. Because an ad-hoc signature can't tell this app apart from any other program, the battery helper accepts no client by default. To use it anyway, name the client it should accept at build time:

   ```bash
   SETUPBAR_HELPER_REQUIREMENT='identifier "com.midzero.kvmhub"' ./build.sh
   ```

   Then any local program that signs itself with that identifier can use the helper (discharge, sleep blocking). Prefer option 1. The setting only applies to an ad-hoc helper; a certificate-signed helper ignores it.

Reinstall the helper from the app when you switch between your own build and an official release. Your own builds don't check for updates automatically (you can turn it on in Settings → General), since the update feed serves the official release.

`tools/make_dmg.sh` makes the drag-to-Applications DMG. Without the Sparkle key it only writes `build/SetupBar-<version>-<build>.dmg` and leaves the website and the update feed alone.

### Good to know

- macOS 26 no longer has the old SMC charging keys (CHTE/CH0B/CH0C). SetupBar uses the charge limit in System Settings, so the limit can't go below 80%.
- Don't run it alongside other apps that handle scrolling, volume or the media keys; events would be handled twice.
- Interface strings are written in Turkish in the code, with the English in `tools/l10n/en.py`. Run `./tools/l10n/generate.sh` after adding a string. See [CONTRIBUTING.md](CONTRIBUTING.md).
- Target names in the source (`KVMHub`, `com.midzero.kvmhub`) come from the app's earlier name; they stay because changing them would reset permissions and break installed helpers.

### License

GPL-3.0; see [LICENSE.txt](LICENSE.txt). The SetupBar name and icon aren't covered by it: forks must use a different name and icon ([NOTICE](NOTICE)). Report security issues as described in [SECURITY.md](SECURITY.md).
