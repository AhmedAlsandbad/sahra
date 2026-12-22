import 'package:flutter/widgets.dart';

/// Tiny bilingual string table (Arabic / English).
class S {
  final bool ar;
  const S._(this.ar);
  const S.lang(this.ar);

  static S of(BuildContext context) =>
      S._(Localizations.localeOf(context).languageCode == 'ar');

  String _t(String a, String e) => ar ? a : e;

  // Navigation
  String get appName => _t('سهرة', 'Sahra');
  String get home => _t('الرئيسية', 'Home');
  String get movies => _t('أفلام', 'Movies');
  String get series => _t('مسلسلات', 'Series');
  String get live => _t('بث مباشر', 'Live TV');
  String get search => _t('بحث', 'Search');
  String get settings => _t('الإعدادات', 'Settings');
  String get myList => _t('قائمتي', 'My List');
  String get matches => _t('ماتشات', 'Matches');
  String get customizeHome => _t('تخصيص الرئيسية', 'Customize home');
  String get homeRowsTab => _t('صفوف الرئيسية', 'Home rows');
  String get hiddenTab => _t('إخفاء أقسام', 'Hide sections');
  String get addRows => _t('ضيف صف', 'Add a row');
  String get resetDefault => _t('رجّع الافتراضي', 'Reset to default');
  String get recentChannels => _t('شاهدتها مؤخراً', 'Recently watched');
  String get favHint => _t('دوس على ⭐ في أي قناة عشان تضيفها هنا', 'Tap ⭐ on any channel to add it here');
  String get sportsChannels => _t('القنوات الرياضية', 'Sports channels');
  String get noSports => _t('ملقيناش أقسام رياضية في اشتراكك', 'No sports sections found in your package');
  String get watchingNow => _t('بتتفرج عليه حالياً', 'Watching now');
  String watchedOf(int w, int t) => _t('شاهدت $w من $t حلقة', '$w of $t episodes watched');
  String get myListEmpty => _t('ضيف أفلام ومسلسلات لقائمتك من زر "أضف لقائمتي"', 'Add titles with the "My List" button');
  String get top10 => _t('جديد سهرة: أحدث 10', 'New on Sahra: Top 10');
  String get topRated => _t('الأعلى تقييماً', 'Top rated');
  String get moreInfo => _t('تفاصيل', 'More info');
  String get allSections => _t('كل الأقسام', 'All sections');
  String get seeAll => _t('عرض الكل', 'See all');

  // Login
  String get loginTitle => _t('أضف اشتراكك', 'Add your subscription');
  String get loginSubtitle =>
      _t('بيانات Xtream من مزوّد الخدمة', 'Your Xtream details from your provider');
  String get server => _t('رابط السيرفر', 'Server URL');
  String get username => _t('اسم المستخدم', 'Username');
  String get password => _t('كلمة المرور', 'Password');
  String get connect => _t('اتصال', 'Connect');
  String get loginFailed =>
      _t('فشل الاتصال، راجع البيانات', 'Connection failed, check your details');

  // Home
  String get continueWatching => _t('كمّل المشاهدة', 'Continue watching');
  String get continueMovies => _t('كمّل الأفلام', 'Continue movies');
  String get recentMovies => _t('أفلام مضافة حديثاً', 'Recently added movies');
  String get recentSeries => _t('مسلسلات مضافة حديثاً', 'Recently added series');
  String get favorites => _t('قائمتي', 'My List');
  String get firstSync =>
      _t('بنحمّل المكتبة لأول مرة… دي بتحصل مرة واحدة بس',
          'Loading your library for the first time… this only happens once');
  String get syncing => _t('جاري تحديث المكتبة', 'Updating library');
  String get emptyLibrary => _t('المكتبة فاضية', 'Library is empty');

  // Browse
  String get all => _t('الكل', 'All');
  String get sortRecent => _t('الأحدث', 'Newest');
  String get sortName => _t('الاسم', 'Name');
  String get sortRating => _t('التقييم', 'Rating');
  String get filterCategories => _t('فلترة الأقسام', 'Filter categories');
  String items(int n) => _t('$n عنصر', '$n items');

  // Details
  String get play => _t('تشغيل', 'Play');
  String get resume => _t('كمّل', 'Resume');
  String get startOver => _t('من الأول', 'Start over');
  String get addFav => _t('أضف لقائمتي', 'My List');
  String get removeFav => _t('في قائمتي', 'In My List');
  String get season => _t('الموسم', 'Season');
  String get episode => _t('الحلقة', 'Episode');
  String get noEpisodes => _t('مفيش حلقات', 'No episodes');
  String get cast => _t('الممثلين', 'Cast');
  String minutesLeft(int m) => _t('فاضل $m د', '$m min left');
  String minutes(int m) => _t('$m د', '$m min');
  String se(int s, int e) => 'S$s:E$e';
  String get loadFailed => _t('حصلت مشكلة في التحميل', 'Failed to load');
  String get retry => _t('حاول تاني', 'Retry');

  // Player
  String get nextEpisode => _t('الحلقة الجاية', 'Next episode');
  String get playbackError => _t('خطأ في التشغيل', 'Playback error');

  // Search
  String get searchHint =>
      _t('دوّر على فيلم، مسلسل، أو قناة…', 'Search movies, series or channels…');
  String get noResults => _t('مفيش نتايج', 'No results');
  String get searchShortcut => _t('Ctrl/⌘ + K للبحث من أي مكان',
      'Ctrl/⌘ + K to search from anywhere');

  // Settings
  String get account => _t('الحساب', 'Account');
  String get expires => _t('ينتهي في', 'Expires');
  String get refreshLibrary => _t('تحديث المكتبة', 'Refresh library');
  String get lastSync => _t('آخر تحديث', 'Last updated');
  String get language => _t('اللغة', 'Language');
  // Not "Log out": this deletes the playlist from the device (see the
  // confirmation in settings), so the label says so.
  String get logout => _t('حذف القائمة', 'Remove playlist');
  String get traktHelp => _t(
      'في إعدادات تطبيق Trakt للتطوير، استخدم http://localhost كـ Redirect URI. سهرة بيربط الحساب بكود الجهاز؛ الصق بيانات التطبيق هنا.',
      'For a Trakt development app, use http://localhost as the Redirect URI. Sahra connects using a device code; paste your app credentials here.');
  String get save => _t('حفظ', 'Save');
  String get traktConnect => _t('ربط حساب Trakt', 'Connect Trakt');
  String get traktConnected => _t('متصل بـ Trakt', 'Connected to Trakt');
  String get traktDisconnect => _t('فصل', 'Disconnect');
  String get traktEnterCode => _t('افتح الرابط واكتب الكود ده:',
      'Open the link and enter this code:');
  String get openLink => _t('افتح الرابط', 'Open link');
  String get waiting => _t('مستني الموافقة…', 'Waiting for approval…');
  String get traktFailed => _t('الربط ما نجحش', 'Connection failed');
  String get cancel => _t('إلغاء', 'Cancel');
  String get traktScrobbleNote => _t(
      'أي حاجة بتتفرج عليها بتتسجّل في Trakt تلقائياً، واللي بتوصل فيه 80% بيتعلّم متشاف.',
      'Everything you watch is scrobbled automatically; 80%+ is marked watched.');
}
