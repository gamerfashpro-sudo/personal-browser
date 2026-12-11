# Центр безопасности (about:pbsecurity)

Своя страница браузера: уровни защиты, живое состояние защит и кнопка «Забыть всё». Открывается кнопкой-щитом в панели навигации или адресом `about:pbsecurity`.

## Как устроено

- Страница `chrome://browser/content/pbsecurity/pbsecurity.html` (файлы в `overlay/browser/base/content/pbsecurity/`) регистрируется модулем `PbSecurity.sys.mjs` как `about:pbsecurity`. Образец: `about:policies` в Firefox (флаги `ALLOW_SCRIPT | IS_SECURE_CHROME_UI`, страница работает в родительском процессе). Регистрация идёт из JS через `registerFactory`, поэтому C++ не меняется и подходит быстрая сборка.
- Всё, что трогает браузер (настройки, мастер-пароль, расширения, очистка данных), собрано в `pbsecurity-host.js`. Логика страницы (`pbsecurity.js`) от него отделена, поэтому её можно проверять с подставным хостом в обычном браузере.
- Цвета страница берёт у активного стиля (`--panel-*`, `--tabpanel-*` из `styles.css`), так что она меняется вместе с `pb.ui.style`.
- Кнопка в панели создаётся через `CustomizableUI.createWidget` после запуска окна (новая кнопка один раз попадает в панель навигации по умолчанию).
- Патч `0007-security-center.patch`: четыре строки в `browser/base/jar.mn`, одна в `browser/themes/shared/jar.inc.mn`, запись в `browser/modules/moz.build` и два вызова в `BrowserGlue.sys.mjs`.

## Уровни

«Строгий» это значения по умолчанию в этой сборке: при выборе все перечисленные ниже настройки возвращаются к значениям по умолчанию (пользовательские значения стираются). «Обычный» возвращает значения Firefox. «Максимальный» это «Строгий» плюс четыре настройки.

| Настройка | Обычный (значение Firefox) | Строгий | Максимальный |
|---|---|---|---|
| `privacy.trackingprotection.enabled` | false | true | true |
| `privacy.trackingprotection.socialtracking.enabled` | false | true | true |
| `privacy.trackingprotection.emailtracking.enabled` | false | true | true |
| `privacy.annotate_channels.strict_list.enabled` | false | true | true |
| `network.http.referer.disallowCrossSiteRelaxingDefault.top_navigation` | false | true | true |
| `privacy.query_stripping.enabled` и `.pbmode` | false | true | true |
| `privacy.fingerprintingProtection` | false | true | true |
| `dom.security.https_only_mode` | false | true | true |
| `privacy.globalprivacycontrol.enabled` | false | true | true |
| `privacy.resistFingerprinting` | false | false | **true** |
| `media.peerconnection.enabled` | true | true | **false** |
| `network.http.referer.XOriginTrimmingPolicy` | 0 | 0 | **2** |
| `geo.enabled` | true | true | **false** |

Значения Firefox («Обычный») сверены с исходниками 153.9 ESR (`StaticPrefList.yaml`). **При смене базовой версии Firefox их нужно сверить заново.** Настройки `network.prefetch-next`, `network.dns.disablePrefetch`, `network.predictor.enabled` и `media.peerconnection.ice.default_address_only` в уровни не входят: они одинаковы на всех уровнях.

Цена «Максимального»: время всегда по UTC, сайты видят светлую тему, не работают видеозвонки в браузере и определение местоположения, часть сайтов выглядит иначе. Это сказано на странице.

Если настройки не совпадают ни с одним уровнем (например, вы поменяли что-то в `about:config`), страница пишет «свой набор» и ни один уровень не выбран.

## Состояние защит

Страница читает действующие значения настроек, а не хранит своё мнение. Строка «Включено X из Y» считает только проверяемые защиты, расширения в счёт не идут. По умолчанию выключен только мастер-пароль (кнопка «Задать…» открывает стандартное окно Firefox).

## Забыть всё

Период: последний час, сутки или всё время. Что удалять: куки и данные сайтов, история и загрузки, кэш, данные форм. Работает через штатный `Sanitizer` Firefox (`cookiesAndStorage`, `browsingHistoryAndDownloads`, `cache`, `formdata`) с границами по времени из `Sanitizer.getClearRange`. Сохранённые пароли, открытые вкладки и настройки сайтов не затрагиваются. Нужно подтверждение вторым нажатием, оно само сбрасывается через 10 секунд.

## Что проверяет сборка

`scripts/ci/webdriver-check.ps1`: кнопка есть в панели; клик открывает `about:pbsecurity`; страница работает с системным принципалом; по умолчанию уровень «Строгий»; переключение на «Обычный», «Максимальный» и обратно меняет реальные настройки, а «Строгий» не оставляет пользовательских значений; «Забыть всё» удаляет настоящие куки и запись истории за час. Снимки страницы попадают в ветку `ci-results` (`security-center.png`, `security-forget.png`).

Перед проверкой сборка стирает пользовательское значение `privacy.trackingprotection.enabled`: тестовый драйвер принудительно ставит его в false, в обычном профиле его нет.

## Чего пока нет

- Нет строки для ручного разбора, какие настройки изменены в «своём наборе».
- Нет автоочистки при закрытии браузера (в Firefox она есть в настройках: `privacy.sanitize.sanitizeOnShutdown`), это отдельная часть.
- Страница только на русском, без Fluent-файлов, потому что браузер сейчас рассчитан на один язык интерфейса.
- Внешний вид проверен в обычном браузере с подставным хостом во всех шести стилях, в самом браузере по снимкам из сборки.
