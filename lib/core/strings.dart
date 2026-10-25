import 'package:flutter/widgets.dart';

/// Tiny bilingual string table (Arabic / English).
class S {
  final bool ar;
  const S._(this.ar);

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
  String get recentMovies => _t('أفلام مضافة حديثاً', 'Recently added movies');
  String get recentSeries => _t('مسلسلات مضافة حديثاً', 'Recently added series');
  String get favorites => _t('المفضلة', 'Favorites');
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
  String get addFav => _t('أضف للمفضلة', 'Add to favorites');
  String get removeFav => _t('في المفضلة', 'In favorites');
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
  String get logout => _t('تسجيل خروج', 'Log out');
  String get traktHelp => _t(
      'اعمل تطبيق على trakt.tv/oauth/applications/new وحط Redirect URI: urn:ietf:wg:oauth:2.0:oob ، وبعدين الصق البيانات هنا.',
      'Create an app at trakt.tv/oauth/applications/new with Redirect URI urn:ietf:wg:oauth:2.0:oob, then paste its keys here.');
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
