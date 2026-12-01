# Pamnot'u test etmek

GitHub Actions kullanılmıyor: `.github/workflows/build.yml` yalnız elle başlatılır
(**Run workflow**) ve push'larda çalışmaz. Analiz ve testler yerelde çalıştırılır
(`flutter analyze`, `flutter test`); iOS sürümü Mac'te Xcode ile derlenir.

> **Not:** iOS derlemesini ve AlarmKit bağlantısını hiçbir
> otomatik iş denetlemiyor; yayından önce aşağıdaki
> [iOS derleme denetimi (Mac'te, elle)](#ios-derleme-denetimi-macte-elle) adımları bunun yerini alır.

## Kurulum

### Android
1. APK'yı telefona indirin ve açın.
2. Sorulursa tarayıcıya ya da dosya yöneticisine **bilinmeyen uygulamaları yükleme** izni verin.
3. Her derleme farklı bir anahtarla imzalandığından, yeni bir test sürümü kurmadan önce eskisini
   kaldırmanız gerekebilir.

### iPhone ve iPad (Mac ve Xcode gerekir)
iOS uygulamaları cihaza yalnızca Xcode ile imzalanarak kurulabilir.

```bash
git clone https://github.com/Bannercheck/Pamnot.git && cd Pamnot
flutter pub get
open ios/Runner.xcworkspace
```

1. Xcode'da **Runner** ve **PamnotWidgetExtension → Signing & Capabilities** altında **Team**
   olarak ücretli Apple Developer hesabınızı seçin. Uygulama ve widget App Group
   (`group.app.pamnot.shared`) kullandığı için ücretsiz hesap yetmez. **App Groups** altında
   `group.app.pamnot.shared` iki hedefte de işaretli olmalı. Bundle ID başka bir hesapta kayıtlıysa
   iki hedefe aynı eki getirin (ör. `app.pamnot.pamnot.test` ve `app.pamnot.pamnot.test.PamnotWidget`).
2. iPad/iPhone'u kabloyla bağlayın. Cihazda **Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu**
   açık olmalı.
3. Terminalde `flutter run --release` komutunu çalıştırın (birden çok cihaz varsa `-d <cihaz>`).
4. İlk açılışta istenirse **Ayarlar → Genel → VPN ve Aygıt Yönetimi** altında geliştiriciye
   güvenin.

Widget uzantısı (`PamnotWidgetExtension`) projede hazırdır; Xcode'da yalnız Team seçimi ve
App Groups denetimi kalır. Ayrıntılar ve el ile kurulum yedeği:
[`ios/PamnotWidget/README.md`](ios/PamnotWidget/README.md).

### Sahibin Xcode adımları (bir kez)
v3'ün iCloud eşitlemesi, paylaşımı ve toplantı dinlemesi için Runner hedefinin yetenekleri Xcode'da bir kez
açılır. Yetki dosyası (`ios/Runner/Runner.entitlements`) ve `Info.plist` hazırdır; Xcode bunları Apple Developer
hesabındaki uygulama kimliğine bağlar.

`open ios/Runner.xcworkspace` → **Runner** hedefi → **Signing & Capabilities**:

1. **+ Capability → iCloud**: **CloudKit** işaretli; **Containers** altında **`iCloud.app.pamnot`** seçili
   (listede yoksa **+** ile `iCloud.app.pamnot` adıyla oluşturun). Başka kapsayıcı işaretlenmez.
2. **+ Capability → Push Notifications** (CloudKit'in sessiz itmeleri için; `aps-environment`).
3. **+ Capability → Background Modes**: **Audio, AirPlay, and Picture in Picture** (toplantı dinlemesi),
   **Background fetch** ve **Remote notifications** (iCloud eşitlemesi) işaretli; başka kip işaretlenmez.
4. **General → Minimum Deployments**: iOS **17.0** (Runner ve PamnotWidgetExtension).
5. Terminalde `cd ios && pod install && cd ..`.
6. Denetimler (hepsi "ok" demeli):

```bash
ruby tool/ios/check_project.rb ios/Runner.xcodeproj   # project ok
python3 tool/ios/check_ios_config.py                  # ios config ok
python3 tool/ios/check_v3_sources.py                  # v3 sources ok
```

- [ ] Xcode yetenek ekleyince `Runner.entitlements` içinde `iCloud.app.pamnot`, `CloudKit`,
      `aps-environment` ve `group.app.pamnot.shared` kalmalı; `git diff ios/Runner/Runner.entitlements`
      başka bir kapsayıcı ya da yetenek göstermemeli.

### Mac
- **Hazır sürüm:** `pamnot-macos` içindeki zip'i açın. Uygulama imzasız olduğu için ilk açılışta
  macOS engeller: **Sistem Ayarları → Gizlilik ve Güvenlik → Yine de Aç** deyin. Alternatif olarak
  Terminal'de `xattr -dr com.apple.quarantine Pamnot.app` çalıştırın.
- **Kaynaktan:** `flutter run -d macos --release`.

### Windows
`pamnot-windows` klasörünü açın ve `pamnot.exe`'yi çalıştırın. SmartScreen uyarısında
**Ek bilgi → Yine de çalıştır** deyin. `data` klasörü ve DLL'ler `.exe` ile aynı yerde kalmalı.

### iOS derleme denetimi (Mac'te, elle)
Xcode 26 (iOS 26 SDK) kurulu bir Mac'te, deponun kökünde:

```bash
flutter pub get
flutter build ios --release --no-codesign

# Runner AlarmKit'e bağlı olmalı ...
BIN=build/ios/iphoneos/Runner.app/Runner
otool -L "$BIN" | grep AlarmKit
# ... ama zayıf bağla (iOS 17–25'te açılış çökmesin): LC_LOAD_WEAK_DYLIB görünmeli,
# LC_LOAD_DYLIB görünmemeli.
otool -l "$BIN" | grep -B2 AlarmKit.framework
# FoundationModels (toplantı önerileri, iOS 26) de zayıf bağlanmalı:
otool -L "$BIN" | grep FoundationModels
otool -l "$BIN" | grep -B2 FoundationModels.framework
```

- [ ] `flutter build ios --release --no-codesign` hatasız bitmeli (Swift uyarıları kabul, hata yok).
- [ ] `otool -L` çıktısında `/System/Library/Frameworks/AlarmKit.framework/AlarmKit` satırı olmalı.
- [ ] `otool -l | grep -B2 AlarmKit.framework` çıktısında `cmd LC_LOAD_WEAK_DYLIB` olmalı. `LC_LOAD_DYLIB`
      görünürse AlarmKit zayıf bağlanmamıştır: iOS 26'dan eski cihazlarda uygulama açılışta çöker.
- [ ] `otool -l | grep -B2 FoundationModels.framework` çıktısında da `cmd LC_LOAD_WEAK_DYLIB` olmalı
      (`otool -L` satırı yoksa çerçeve hiç bağlanmamıştır; bu da kabul). `LC_LOAD_DYLIB` görünürse
      FoundationModels zayıf bağlanmamıştır: iOS 17–25 cihazlarda uygulama açılışta çöker.
- [ ] Bir **iOS 17 ya da 18 simülatöründe** uygulamayı bir kez açın
      (`flutter run -d <simülatör>`): açılmalı, çökmemeli; görev ve hatırlatıcı düzenleyicide
      **Uyarı türü** görünmemeli.

## Neyi denemeli

**Kelime tahmini**
- [ ] Bir notta "Yarın sabah topl" yazın: toplantı / toplantıya / toplantısı önerilmeli.
- [ ] "gorusme" yazın: "görüşme" önerilmeli.
- [ ] "alışveriş " yazın (boşlukla): "listesi" önerilmeli.
- [ ] İngilizce bir cümle yazın: öneriler İngilizceye geçmeli.
- [ ] Klavyeli cihazda Tab tuşu ilk öneriyi almalı.
- [ ] Notlarda sık yazdığınız bir kelime birkaç saniye sonra önerilerde öne çıkmalı.

**Apple Pencil ve el yazısı**
- [ ] Kalem modunda yazın: çizgi kalınlığı bastırma kuvvetine göre değişmeli.
- [ ] Kalem ilk kez algılandığında "yalnızca kalem çizer" bildirimi çıkmalı. Sonra avucunuz
      ekrana değse de çizmemeli, parmakla sayfa kayabilmeli.
- [ ] Fosforlu kalem, silgi, geri al/yinele, renk ve kalınlık seçimleri çalışmalı.
- [ ] Sayfayı doldurup hızlı yazmaya devam edin: gecikme ya da takılma olmamalı.
- [ ] **Yazıya çevir** (iPad/iPhone/Android): ilk kullanımda dil modeli indirilir, internet
      gerekir.
- [ ] Notu kapatıp açın: mürekkep ve yazı korunmalı.

**Takip, plan ve anımsatıcılar**
- [ ] Bugün ekranındaki hızlı eklemeye "yarın 10:00 diş hekimi" ve "cuma saat 14 sunum" yazın:
      görevler doğru gün ve saatte görünmeli.
- [ ] Görev tamamlayın, kaydırarak silin ve **Geri al** deyin.
- [ ] Alışkanlıkta günleri işaretleyin; seri sayacı değişmeli.
- [ ] Plan'da hafta ve ay görünümü arasında geçin, bir güne görev veya anımsatıcı ekleyin.
- [ ] 2 dakika sonrası için anımsatıcı kurun ve uygulamayı kapatın: bildirim gelmeli.
      İlk seferde bildirim izni istenir. Ayarlar'daki **Deneme bildirimi gönder** de işe yarar.
- [ ] Her gün tekrarlayan bir anımsatıcı kurun.

**Sesle görev ekleme (iPhone)**

Not: `main`'e birleştirmeden önce bu liste cihazda geçilir.

- [ ] Kestirmeler uygulamasında Pamnot altında **Sesle Görev Ekle** eylemi görünmeli (Spotlight'ta
      da).
- [ ] Eylem düğmesine **Sesle Görev Ekle**'yi atayın (Eylem düğmesi olan iPhone'larda): düğmeye
      basınca Sesle ekle ekranı açılıp dinlemeye başlamalı.
- [ ] Arkaya Dokunma: önce Kestirmeler'de tek eylemli bir kestirme oluşturun (Pamnot > Sesle Görev
      Ekle), sonra **Ayarlar > Erişilebilirlik > Dokunma > Arkaya Dokunma**'da onu seçin. Telefonun
      arkasına dokununca ekran açılıp dinlemeli.
- [ ] Sesle Denetim: Pamnot'un Ayarlar > Sesle ekleme bölümündeki adımlarla bir komut kurun.
      Komutu söyleyince ekran açılıp dinlemeli (Sesle Denetim mikrofonu kendisi de kullanır).
- [ ] Siri'ye "Pamnot ile görev ekle" deyin: ekran açılmalı.
- [ ] Bugün ekranındaki hızlı eklemede mikrofon düğmesine dokunun: ekran açılmalı.
- [ ] Safari'nin adres çubuğuna `pamnot://ses` yazın: Pamnot Sesle ekle ekranıyla duraklatılmış açılmalı
      ("Devam etmek için dokun"); mikrofona dokunmadan dinlememeli. Ekran kapanınca altta tek bir ana
      ekran kalmalı; ikinci bir ana ekran açılmamalı.
- [ ] "yarın akşam yedide annemi ara" deyin: önizlemede **Yarın 19:00** ve zil simgesi (hatırlatma
      açık) görünmeli.
- [ ] "saat üçte dişçi" deyin: önizlemede **15:00 ?** görünmeli (saat tahmini).
- [ ] Önizlemede **Düzelt**'e dokunun: metni düzeltip kaydedebilmelisiniz.
- [ ] Önizlemedeyken ekranı ✕ ile kapatın: görev kaydedilmemeli.
- [ ] Bir görev söyleyip hemen telefonu kilitleyin: görev kaydedilmeli. Geri dönünce
      **Kilitlenirken kaydedildi** görünmeli; mikrofon kendiliğinden açılmamalı.
- [ ] Bildirim izni hiç sorulmamışken saatli bir görev söyleyip ("yarın 10'da toplantı") hemen
      kilitleyin: geri dönünce bildirim izni sorulmalı, mikrofon kapalıyken.
- [ ] Ekran açık ve **Duraklatıldı** yazarken Eylem düğmesine (ya da kestirmeye) yeniden basın:
      dinleme başlamalı. Dinlerken basınca bir şey değişmemeli.
- [ ] Bir cümlenin yarısında uçak modunu açın: söylenen kaybolmamalı; önizlemede geri sayım olmadan
      **Kaydet** ile kaydedilebilmeli.
- [ ] Mikrofon ya da Konuşma Tanıma iznini reddedin: ekranda **Ayarlar'ı Aç** çıkmalı ve iOS
      Ayarlar'da Pamnot'u açmalı. Sistem izni bir daha sorulmamalı.
- [ ] **Ayarlar > Genel > Klavye**'de Dikte kapalıyken ekranı açın: Dikte'yi açmaya yönlendirmeli.
- [ ] VoiceOver açıkken bir görev söyleyin: önizlemede geri sayım olmamalı; görev **Kaydet** ile
      kaydedilmeli. Dinleme başlarken VoiceOver "Dinliyorum" dememeli ve tanınan metne VoiceOver'ın
      sesi karışmamalı.
- [ ] Pamnot'ta **Ayarlar > Sesle ekleme > Tanınan metinleri sakla**'yı açın ve birkaç gerçek görev
      söyleyin. **Son tanınanlar** listesinde saatlerin nasıl yazıldığına bakın ("10'da" mı, "onda"
      mı) ve örnekleri paylaşın; ayrıştırıcı gerekirse bunlara göre düzeltilir. **Temizle** listeyi
      boşaltmalı.

Uygulama silinip kurulursa Eylem düğmesine ve Arkaya Dokunma'ya atanan kestirme yeniden seçilmelidir.

**Genel**
- [ ] Ayarlar'dan dili (Türkçe/English) ve temayı (açık/koyu) değiştirin.
- [ ] Uygulamayı tamamen kapatıp açın: tüm veriler yerinde olmalı.
- [ ] Android'de ana ekrana **Pamnot · Bugün** widget'ını ekleyin. Görev ekleyip tamamlayınca
      widget güncellenmeli; widget'a dokununca uygulama Bugün ekranında açılmalı.

**Liste widget'ı (iPhone ve iPad)**
- [ ] Ana ekrana **Pamnot · Liste** widget'ını küçük, orta ve büyük boyutta ekleyin.
- [ ] Widget'a uzun basıp **Widget'ı Düzenle** deyin: liste ve kutu seçimi çalışmalı; seçim
      widget'a yansımalı.
- [ ] Bir satırın dairesine dokunun: görev widget'ta bitmiş görünmeli; uygulamayı açınca da
      bitmiş olmalı.
- [ ] Widget'ın boş bir yerine dokunun: uygulama o listeyle açılmalı.
- [ ] Koyu temada ve iOS 26'nın cam (saydam) görünümünde yazılar okunabilmeli.
- [ ] Eski **Pamnot · Bugün** widget'ı hâlâ eklenebilmeli ve güncellenmeli.

**Kestirme kılavuzu ve PiP (iPhone ve iPad)**
- [ ] Kılavuz açıkken ve bir adım kartı açıkken, **Ayarlar'ı aç**'a dokunmadan önce ekranın sol üst
      köşesinde (uygulama çubuğunun üstünde) küçük bir video kutusu görünmemeli.
- [ ] Kartı açıp hemen **Ayarlar'ı aç**'a dokunun: video yine PiP olarak açılmalı.
- [ ] Kartı açıp kapatın ya da kılavuzdan geri çıkın: müzik çalıyorsa etkilenmemeli; kılavuz dışında
      hiçbir yerde video kutusu kalmamalı.
- [ ] Ayarlar > **Kestirmeler ve Siri**'de Eylem düğmesi adımında **Ayarlar'ı aç**'a dokunun: kılavuz
      videosu sağ altta Resim içinde Resim (PiP) olarak oynamalı ve Ayarlar açılmalı.
- [ ] Ayarlar'da sayfalar arasında gezinin: video oynamayı sürdürmeli.
- [ ] Pamnot'a dönün: PiP penceresi kapanmalı.
- [ ] Müzik ya da podcast çalarken **Ayarlar'ı aç**'a dokunun: müzik kesilmemeli, videonun sesi
      olmamalı.
- [ ] **Kısayolu çalıştır**: Pamnot dinler hâlde açılmalı ve adım **Tamam** olmalı.
- [ ] Eylem düğmesi olmayan bir iPhone'da ve iPad'de kartlar düzgün görünmeli.
- [ ] İlk sesli kayıttan sonra Bugün ekranında kılavuz kartı bir kez görünmeli.

**Alarm (iOS 26 ve üstü, gerçek cihaz)**
- [ ] Bir hatırlatıcıda (ya da saatli bir görevde) **Uyarı türü → Alarm**'ı seçin: ilk seçimde iOS
      alarm izni sorulmalı. İzin verince seçim **Alarm**'da kalmalı.
- [ ] Kaydedince, bildirim izni hiç sorulmamışsa bir kez sorulmalı (alarm izni kapanırsa bildirim
      olarak hatırlatmak için).
- [ ] Telefon **sessiz moddayken ve kilitliyken** alarmın saatini bekleyin: alarm tam ekran çalmalı,
      başlıkta görevin adı görünmeli (adında `%` olan bir görevle de deneyin: `%50 indirim`).
- [ ] **Ertele**: alarm susmalı ve dokuz dakika sonra yeniden çalmalı. **Kapat**: alarm susmalı ve
      tekrar çalmamalı.
- [ ] İzin isteminde **İzin Verme** deyin: seçim **Bildirim**'e dönmeli ve "Alarm izni kapalı"
      açıklaması görünmeli.
- [ ] Alarm kurulu bir öğe varken **Ayarlar > Pamnot > Alarmlar** iznini kapatıp Pamnot'a dönün: öğe
      bildirim olarak hatırlatılmalı (saatinde bildirim gelmeli, alarm çalmamalı).

**Takvim (iPhone ve iPad)**
- [ ] İlk açılışta takvim izni sorulmamalı. Plan'da **Takvimi göster**'e ilk dokunuşta sorulmalı;
      izin verince haftanın etkinlikleri salt okunur görünmeli.
- [ ] İzin isteminde **İzin Verme** deyin: Plan'da "Takvim erişimi kapalı — Ayarlar'ı aç" çıkmalı ve
      dokununca iOS Ayarlar'da Pamnot açılmalı; görevler ve hatırlatıcılar görünmeye devam etmeli.
- [ ] **Ayarlar > Uygulamalar > Takvim > Takvim Hesapları**'na bir Outlook (Outlook.com ya da
      Exchange) hesabı ekleyin: o hesabın etkinlikleri Plan'da görünmeli ve **Görünecek takvimler**
      listesinde seçilebilmeli.
- [ ] Gece yarısını aşan bir etkinlik (23:00–01:00) ertesi gün 00:00'dan başlıyor görünmeli.
- [ ] Pamnot Plan'da açıkken **Ayarlar > Pamnot > Takvimler** iznini kapatıp geri dönün: etkinlikler
      kaybolmalı, uygulama çökmemeli ve "Takvim erişimi kapalı" görünmeli.
- [ ] Outlook hesabı ekli iPhone'da etkinlikler kendi takviminin rengiyle **Gün**, **Hafta** ve **Ay**
      görünümlerinde görünmeli; tüm gün etkinlikleri üstte **Gün boyu** satırında olmalı.
- [ ] **Pamnot görevleri** düğmesini kapatın: yalnız takvim etkinlikleri kalmalı; açınca görevler ve
      anımsatıcılar geri gelmeli.
- [ ] Saatli bir görevi basılı tutup sürükleyin (15 dk adımlarla): yeni saat görünmeli ve bildirimi ya da
      alarmı yeni saatte gelmeli, eski saatte gelmemeli.
- [ ] Yinelenen bir anımsatıcıyı sürükleyin: "Tekrarlayan anımsatıcının saati … oldu" yazmalı ve serinin
      sonraki tekrarları da yeni saatte olmalı.
- [ ] iPhone dikeyde hafta görünümü 3 gün göstermeli ve yana kaydırılmalı; iPad'de 7 gün görünmeli.
- [ ] 200 etkinlikli bir haftada kaydırma akıcı olmalı (takılma yok).
- [ ] **Ayarlar > Erişilebilirlik > Ekran ve Metin Boyutu > Daha Büyük Metin**'i en büyüğe alın: Plan'da
      taşma ya da kesik yazı olmamalı.
- [ ] VoiceOver ile bir görev kartını okutun: "Görev: …, 10:00" gibi okunmalı; etkinlik "Etkinlik: …",
      anımsatıcı "Anımsatıcı: …".

**Toplantı notu (iOS 26 ve üstü, gerçek cihaz)**
- [ ] Notlar > **Toplantılar** > **Dinlemeyi başlat**: ilk dokunuşta mikrofon izni sorulmalı; Türkçe ve
      İngilizce konuşmada canlı transkript paragraflar hâlinde akmalı.
- [ ] Dil modeli ilk kez inerken "Hazırlanıyor…" görünmeli; uçak kipinde ve model yokken "Bu dil için yazıya
      dökme modeli indirilemedi." çıkmalı.
- [ ] Dinlerken ekranı kilitleyin: dinleme sürmeli ve iOS'un mikrofon göstergesi açık kalmalı; açınca metin
      kesintisiz devam etmeli.
- [ ] Dinlerken telefon çağrısı alın: dinleme duraklamalı ("Dinleme kesildi. Devam etmek için dokun.");
      çağrıdan sonra kendiliğinden başlamamalı, dokununca devam etmeli.
- [ ] 2 saatlik bir kayıt: uygulama akıcı kalmalı, **Bitir** deyince toplantı notu kaydedilmeli.
- [ ] Dinlerken uygulamayı uygulama değiştiriciden kapatıp açın: o ana kadarki metin toplantı notunda
      durmalı.
- [ ] Apple Intelligence açık cihazda sonuç ekranında **Önerilen görevler** gelmeli ve **Plana ekle** ile
      eklenebilmeli; Apple Intelligence kapalı cihazda bölüm hiç görünmemeli.
- [ ] Kestirmeler'de **Toplantıyı Dinle** eylemi görünmeli; Eylem düğmesine atanınca Pamnot açılıp dinlemeye
      başlamalı.
- [ ] iOS 18 cihazda Toplantılar "Toplantı notu için iOS 26 gerekir." demeli.
- [ ] Sesli görev akışı eskisi gibi olmalı: sesle görev kaydedildikten sonra mikrofon yeniden açılmamalı.

**iCloud eşitleme (aynı Apple Kimliği, iPhone ve iPad)**
- [ ] İki cihazda da Pamnot'u açın: ilk eşitlemede hazır listeler (Kişisel, İş, …) birleşmeli, iki
      cihazın görevleri de kalmalı; Ayarlar > **iCloud** "Açık" ve "Son eşitleme …" demeli.
- [ ] Bir cihazda görev ekleyin, düzenleyin, tamamlayın, silin: diğerine uygulama açıkken birkaç saniyede,
      arka plandayken bir süre sonra gelmeli.
- [ ] Uçak kipinde yapılan değişiklik bağlantı gelince gitmeli.
- [ ] Mürekkepli bir not diğer cihazda aynı çizgilerle açılmalı.
- [ ] Aynı görevi iki cihazda çevrim dışıyken farklı değiştirin, sonra bağlayın: biri kazanmalı ve
      kaybeden sürüm Ayarlar > iCloud > **Çakışma kopyaları**'nda görünmeli.
- [ ] iCloud'dan çıkıp başka hesapla girin: "iCloud hesabı değişti" sorusu gelmeli. **Hayır**: bu cihazın
      verisi arşive alınmalı ve yeni hesabın verisi inmeli. **Evet** (ayrı denemede): bu cihazın verisi yeni
      hesaba yüklenmeli.
- [ ] **Şimdi eşitle**, eşitlemeyi kapatma ve **iCloud'daki Pamnot verilerini sil** (onaydan sonra bu
      cihazdaki veri kalmalı, eşitleme kapanmalı) çalışmalı.
- [ ] 5 000 görevle ilk eşitlemede arayüz akıcı kalmalı.
- [ ] iCloud depolaması doluyken Ayarlar > iCloud "iCloud depolaması dolu" demeli.

**iCloud paylaşımı (iki hesap, iki cihaz)**

İki ayrı Apple Kimliği, iki cihaz: A (sahip) ve B (katılımcı).

- [ ] A "Okul" listesini **Paylaş** ile B'ye iMessage'la paylaşsın; ayrı bir denemede WhatsApp bağlantısıyla.
      B bağlantıyı açıp kabul edince liste B'de kişi simgesiyle **Benimle paylaşılan** olarak gelmeli.
- [ ] B'nin kendi listeleri A'da **görünmemeli**; A'nın paylaşmadığı listeler (ve notlar, anımsatıcılar,
      alışkanlıklar, toplantı notları) B'de **görünmemeli**.
- [ ] İki yönde görev ekleme, düzenleme ve tamamlama karşı cihaza gelmeli.
- [ ] Daveti henüz kabul etmemiş bir kişi kişiler listesinde soluk ve "Daveti bekliyor" etiketiyle görünmeli
      ve ona görev atanamamalı.
- [ ] A bir görevi B'ye atasın: alarm ya da hatırlatma **yalnız B'de** çalmalı, A'da çalmamalı; B'ye "Size bir
      görev atandı: …" gelmeli.
- [ ] B atanan görevi tamamlayınca A'ya "Atadığınız görev tamamlandı: …" gelmeli.
- [ ] Matris'te **Bana atananlar** süzgeci yalnız B'ye atanan görevleri göstermeli.
- [ ] Ayarlar > iCloud > **Gruplar**'da bir grup kurun ve listeyi grupla paylaşın: gruptaki kişiler
      paylaşıma eklenmeli, tek bağlantı gönderilmeli.
- [ ] B **Listeden ayrıl** desin: liste B'den kalkmalı, A'da kalmalı.
- [ ] A **Paylaşımı durdur** desin: liste B'den kalkmalı, A'da aynen kalmalı.
- [ ] Pamnot yüklü olmayan bir cihazda davet bağlantısı App Store'a gitmeli.
- [ ] B'de Pamnot uygulama değiştiriciden kapatılmışken A bir değişiklik yapsın: değişiklik B'de Pamnot
      açılınca gelmeli (kabul edilen sınır: kapalı uygulamaya sessiz itme ulaşmaz).

**Son uyarı (iPhone)**
- [ ] Saatli bir görevi tamamlamadan bırakın: vadeden 1 saat sonra "Zamanı geçti: …" bildirimi gelmeli.
- [ ] Yalnız tarihli bir görev: ertesi gün 09:00'da son uyarı gelmeli.
- [ ] Kilit ekranında bildirimi basılı tutup **Kapat**'a dokunun: Pamnot açılmadan görev tamamlanmalı.
- [ ] **Ertele**: Pamnot tarih-saat seçicisiyle açılmalı (Bu akşam / Yarın / Haftaya); seçilen yeni vadede
      bildirim ya da alarm kurulmalı.
- [ ] 6 görev aynı anda gecikince tek tek bildirim yerine tek özet ("6 görevin zamanı geçti") gelmeli;
      dokununca geciken görevler listesi açılmalı.
- [ ] Ayarlar'da **Zamanı geçen görevler için son uyarı** kapalıyken hiç son uyarı gelmemeli.

Bir sorun görürseniz ekran görüntüsü ve kısa bir açıklama yeterli: hangi cihaz, ne yaptınız,
ne bekliyordunuz.

## Yayın (App Store)

Mağaza sürümü ücretsiz Apple kimliğiyle gönderilemez ve Mac'te Xcode 26 ya da sonrası gerekir.
App Store Connect yanıtları ve inceleme notu taslağı:
[uyum belgesi](docs/superpowers/specs/2026-11-23-app-store-compliance.md) §5.

1. Apple Developer Program üyeliği; App Store Connect'te uygulama kaydı (bundle ID
   `app.pamnot.pamnot`).
2. `pubspec.yaml` içindeki `version:` her yüklemede artan bir derleme numarası alır (`1.0.0+2`, …). v3
   yüklemesi **derleme 9**'dur (`1.0.0+9`).
3. Xcode 26+: `flutter build ipa --release`, sonra Transporter ya da Organizer ile yükleyin.
4. Önce TestFlight (dahili test): gerçek cihazda bu dosyadaki kontrol listeleri ve uyum belgesinin
   §3 ve §4 maddeleri. **Xcode > Product > Archive > Generate Privacy Report** ile (Organizer'da
   arşivin üzerinde) ML Kit bildirimlerini doğrulayın.
5. App Store Connect alanları doldurulur (App Privacy, yaş derecelendirmesi, kategori, ekran
   görüntüleri, destek ve gizlilik adresi, inceleme notu), sonra **Submit for Review**. İnceleme
   notuna uyum belgesi §4.4 (arka plan kipleri), §4.5 (toplantı notu) ve §5.5'teki (iCloud, paylaşım, son
   uyarı) İngilizce metinler eklenir; 2.5.4 gerekçesiyle red gelirse geri çekilme yolu §4.4'tedir. App
   Privacy yanıtları §5.1'deki v3 ekine göre verilir. Gizlilik
   adresi [`PRIVACY.md`](PRIVACY.md)'nin GitHub sayfasıdır (`lib/services/links.dart`); depo
   herkese açık değilse oradaki iki sabit değiştirilir.
6. `CLAUDE.md` kuralı: yayından önce `security-audit` tam denetimi çalıştırılır. Derleme 9 için denetim bu
   dalın son push'undan sonra çalışır; `confirmed` yüksek ve kritik bulgular kapanmadan yükleme yapılmaz.
7. Yüklemeden önce aşağıdaki CloudKit şeması üretime aktarılmış olmalı.

### CloudKit şemasını üretime aktarma (yayından önce zorunlu)

Xcode'dan çalışan derlemeler CloudKit'in **geliştirme** ortamını, TestFlight ve App Store derlemeleri
**üretim** ortamını kullanır. Şema üretime aktarılmazsa mağaza sürümünde eşitleme ve paylaşım çalışmaz.

1. Geliştirme derlemesiyle (`flutter run --release` Xcode imzasıyla) iCloud eşitlemesi açıkken her kayıt
   türünden birer kayıt oluşturun: bir liste, bir görev, bir mürekkepli not, bir anımsatıcı, bir alışkanlık ve
   bir toplantı notu; ayrıca bir listeyi paylaşın (paylaşım kaydı oluşsun).
2. [CloudKit Console](https://icloud.developer.apple.com/) > `iCloud.app.pamnot` > **Development** >
   **Schema** > **Record Types**: `List`, `Task`, `Note`, `Reminder`, `Habit`, `Meeting` türleri ve
   alanlarında `payload`, `payloadAsset`, `ink`, `updatedAt`, `deleted` görünmeli (`cloudkit.share` türü de).
3. **Deploy Schema Changes to Production** ile aktarın ve özeti onaylayın.
4. TestFlight derlemesiyle (üretim ortamı) iki cihazda eşitlemeyi ve paylaşımı yeniden deneyin.

- [ ] Şema üretimde; TestFlight derlemesinde eşitleme ve paylaşım çalışıyor.
