#include "installercontroller.h"
#include "terminalsession.h"

#include <QCoreApplication>
#include <QCalendar>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileDevice>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJSValue>
#include <QLocale>
#include <QNetworkInterface>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QStorageInfo>
#include <QTextStream>
#include <QTimeZone>
#include <QTimer>
#include <QCollator>
#include <algorithm>
#ifdef Q_OS_UNIX
#include <pwd.h>
#endif

namespace {
QString installerStateDirectory()
{
    const QString configured = qEnvironmentVariable("MEOARCH_INSTALLER_STATE_DIR");
    return configured.isEmpty()
        ? QDir(QStandardPaths::writableLocation(QStandardPaths::TempLocation)).absoluteFilePath(QStringLiteral("meoarch-installer"))
        : configured;
}

QVariantMap row(std::initializer_list<std::pair<const char *, QVariant>> values)
{
    QVariantMap result;
    for (const auto &value : values)
        result.insert(QString::fromLatin1(value.first), value.second);
    return result;
}

QString utf8LocaleId(QString value)
{
    static const QRegularExpression whitespaceRe(QStringLiteral("\\s+"));
    value = value.section(whitespaceRe, 0, 0).trimmed();
    value.replace(QStringLiteral(".utf8"), QStringLiteral(".UTF-8"), Qt::CaseInsensitive);
    return value;
}

bool jsonFlag(const QJsonValue &value)
{
    // util-linux lsblk JSON has used both JSON booleans and numeric/string
    // representations across versions and column combinations. Treat all
    // normal forms consistently so RO/RM/HOTPLUG/ROTA cannot silently flip.
    if (value.isBool())
        return value.toBool();
    if (value.isDouble())
        return value.toInt() != 0;
    const QString text = value.toString().trimmed().toLower();
    return text == QStringLiteral("1") || text == QStringLiteral("true")
           || text == QStringLiteral("yes") || text == QStringLiteral("on");
}

bool hasMountedFilesystem(const QJsonObject &device)
{
    // lsblk represents an unmounted device as [null] on some releases.  An
    // array being non-empty is not evidence of a mounted filesystem.
    for (const QJsonValue &mountpoint : device.value(QStringLiteral("mountpoints")).toArray()) {
        if (!mountpoint.toString().trimmed().isEmpty())
            return true;
    }
    return false;
}

bool hasMountedDescendant(const QJsonObject &device)
{
    if (hasMountedFilesystem(device))
        return true;
    for (const QJsonValue &child : device.value(QStringLiteral("children")).toArray()) {
        if (hasMountedDescendant(child.toObject()))
            return true;
    }
    return false;
}

bool hasActiveMappedDescendant(const QJsonObject &device)
{
    for (const QJsonValue &childValue : device.value(QStringLiteral("children")).toArray()) {
        const QJsonObject child = childValue.toObject();
        if (child.value(QStringLiteral("type")).toString() != QStringLiteral("part"))
            return true;
        if (hasActiveMappedDescendant(child))
            return true;
    }
    return false;
}

bool hasProtectedMountedDescendant(const QJsonObject &device)
{
    static const QSet<QString> protectedMounts{
        QStringLiteral("/"), QStringLiteral("/boot"), QStringLiteral("/usr"),
        QStringLiteral("/etc"), QStringLiteral("/var"), QStringLiteral("/home"),
        QStringLiteral("/opt"), QStringLiteral("/run"), QStringLiteral("/proc"),
        QStringLiteral("/sys"), QStringLiteral("/dev"), QStringLiteral("/tmp")
    };
    for (const QJsonValue &mountpoint : device.value(QStringLiteral("mountpoints")).toArray()) {
        const QString target = mountpoint.toString().trimmed();
        if (protectedMounts.contains(target) || target.startsWith(QStringLiteral("/run/archiso")))
            return true;
    }
    for (const QJsonValue &child : device.value(QStringLiteral("children")).toArray()) {
        if (hasProtectedMountedDescendant(child.toObject()))
            return true;
    }
    return false;
}

QString conciseProcessFailure(QString output)
{
    // The backend writes diagnostics through tee so the persistent log and
    // GUI receive the same facts. Keep the GUI copy readable and bounded.
    output.remove(QRegularExpression(QStringLiteral("\\x1B\\[[0-?]*[ -/]*[@-~]")));
    // The generated credentials file contains a shadow-compatible password
    // hash. It must not turn into a GUI error if a backend diagnostic happens
    // to include it. Raw passwords are never passed on an argv, but redact a
    // hash-shaped value defensively as well.
    output.replace(QRegularExpression(QStringLiteral("\\$[156]\\$[^\\s:]+")),
                   QStringLiteral("[redacted password hash]"));
    const QStringList lines = output.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    QStringList tail;
    for (auto it = lines.crbegin(); it != lines.crend() && tail.size() < 8; ++it)
        tail.prepend(it->trimmed());
    return tail.join(QLatin1Char('\n')).left(1600);
}

bool hasVerifiedCompletionEvent(const QString &eventsPath, qint64 startOffset)
{
    QFile events(eventsPath);
    if (!events.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    // A failed prior run may have left a terminal event in the shared Live
    // state directory. Only events written after this backend process was
    // launched can authorize the current GUI session. If the backend rotated
    // the file, start at its new beginning instead.
    if (startOffset < 0 || startOffset > events.size())
        startOffset = 0;
    if (!events.seek(startOffset))
        return false;

    QJsonObject lastStage;
    while (!events.atEnd()) {
        const QByteArray line = events.readLine().trimmed();
        if (line.isEmpty())
            continue;
        QJsonParseError parseError;
        const QJsonDocument document = QJsonDocument::fromJson(line, &parseError);
        if (parseError.error != QJsonParseError::NoError || !document.isObject())
            continue;
        const QJsonObject event = document.object();
        if (event.value(QStringLiteral("event")).toString() == QStringLiteral("stage"))
            lastStage = event;
    }

    return lastStage.value(QStringLiteral("id")).toString() == QStringLiteral("complete")
           && lastStage.value(QStringLiteral("progress")).toInt(-1) == 100;
}

// The backend appends one {"event":"failed",...} record when it exits early.
// Only a record from this run that states diskTouched=false proves that no
// disk-writing command started; anything else fails closed as "touched".
bool failedBeforeDiskWork(const QString &eventsPath, qint64 startOffset)
{
    QFile events(eventsPath);
    if (!events.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    if (startOffset < 0 || startOffset > events.size())
        startOffset = 0;
    if (!events.seek(startOffset))
        return false;
    QJsonObject failure;
    while (!events.atEnd()) {
        const QByteArray line = events.readLine().trimmed();
        if (line.isEmpty())
            continue;
        QJsonParseError parseError;
        const QJsonDocument document = QJsonDocument::fromJson(line, &parseError);
        if (parseError.error != QJsonParseError::NoError || !document.isObject())
            continue;
        const QJsonObject event = document.object();
        if (event.value(QStringLiteral("event")).toString() == QStringLiteral("failed"))
            failure = event;
    }
    const QJsonValue touched = failure.value(QStringLiteral("diskTouched"));
    return touched.isBool() && !touched.toBool();
}

bool isSupportedNetworkHandoffProfile(const QString &path, const QString &type)
{
    // Only copy profiles that have a complete, portable interpretation in the
    // installed system. Do not silently degrade enterprise Wi-Fi, VPN, static
    // routing, or a credential-provider-owned connection.
    QSettings profile(path, QSettings::IniFormat);
    profile.beginGroup(QStringLiteral("ipv4"));
    const QString ipv4Method = profile.value(QStringLiteral("method"), QStringLiteral("auto")).toString();
    profile.endGroup();
    if (ipv4Method != QStringLiteral("auto"))
        return false;
    if (type == QStringLiteral("802-3-ethernet"))
        return true;

    profile.beginGroup(QStringLiteral("802-1x"));
    const bool enterprise = !profile.allKeys().isEmpty();
    profile.endGroup();
    if (enterprise)
        return false;
    profile.beginGroup(QStringLiteral("802-11-wireless-security"));
    const QString keyManagement = profile.value(QStringLiteral("key-mgmt")).toString();
    const bool hasWifiSecurity = !profile.allKeys().isEmpty();
    profile.endGroup();
    // No security group means open Wi-Fi. OWE, WPA2-PSK and WPA3-SAE are the
    // supported portable forms. Do not guess at a more complex profile.
    return !hasWifiSecurity || keyManagement == QStringLiteral("wpa-psk")
           || keyManagement == QStringLiteral("sae") || keyManagement == QStringLiteral("owe");
}
}

InstallerController::InstallerController(const QStringList &arguments, QObject *parent)
    : QObject(parent),
      m_productionMode(arguments.contains(QStringLiteral("--production"))),
      m_realInstallEnabled(m_productionMode && arguments.contains(QStringLiteral("--enable-real-install"))),
      m_systemActionsEnabled(m_productionMode && arguments.contains(QStringLiteral("--enable-system-actions")))
{
    m_terminalSession = new TerminalSession(this);
    connect(m_terminalSession, &TerminalSession::changed, this, &InstallerController::diagnosticConsoleChanged);
    const QLocale systemLocale = QLocale::system();
    // The installer exposes only its reviewed English and Simplified Chinese
    // catalogs. Start with the language of the Live session whenever it has a
    // matching catalog; the user can still choose either language explicitly.
    // The installer currently ships one Chinese catalog. Resolve every
    // Chinese system locale to it so a Chinese Live desktop never starts with
    // an English installer just because its region uses a different script.
    const QString initialUiLanguage = systemLocale.language() == QLocale::Chinese
        ? QStringLiteral("zh_CN") : QStringLiteral("en");
    m_connectivityManager = new QNetworkAccessManager(this);
    m_firmwareMode = QFileInfo::exists(QStringLiteral("/sys/firmware/efi"))
        ? QStringLiteral("uefi") : QStringLiteral("bios");
    // The Live installer runs inside a single Cage kiosk surface, so spawning
    // Konsole/xterm does not provide a usable diagnostic path. Offer an
    // embedded command console instead. Commands are deliberately executed as
    // the unprivileged Live user with no_new_privs and an empty capability
    // bounding set; the root-owned installer process never exposes a root shell.
    m_diagnosticConsoleAvailable = QFileInfo(QStringLiteral("/usr/bin/setpriv")).isExecutable()
                                   && QFileInfo(QStringLiteral("/usr/bin/env")).isExecutable()
                                   && QFileInfo(QStringLiteral("/usr/bin/bash")).isExecutable();

    m_selections = {
        {QStringLiteral("schemaVersion"), 1},
        {QStringLiteral("preferences"), QVariantMap{{QStringLiteral("uiLanguage"), initialUiLanguage},
                                                      {QStringLiteral("secondaryCalendar"), QStringLiteral("none")},
                                                      {QStringLiteral("hebcalEnabled"), false}}},
        {QStringLiteral("locale"), QVariantMap{{QStringLiteral("systemLocale"), QStringLiteral("en_US.UTF-8")},
                                               {QStringLiteral("sysLanguage"), QStringLiteral("en_US")},
                                               {QStringLiteral("sysEncoding"), QStringLiteral("UTF-8")},
                                               {QStringLiteral("formatCountry"), QStringLiteral("US")},
                                               {QStringLiteral("formatLocale"), QStringLiteral("en_US.UTF-8")},
                                               {QStringLiteral("timezone"), QStringLiteral("UTC")},
                                               {QStringLiteral("keyboardLayout"), QStringLiteral("us")}}},
        {QStringLiteral("network"), QVariantMap{{QStringLiteral("mode"), QStringLiteral("networkmanager")},
                                                  {QStringLiteral("handoffEnabled"), false}}},
        {QStringLiteral("privacy"), QVariantMap{{QStringLiteral("firewall"), true}}},
        {QStringLiteral("software"), QVariantMap{{QStringLiteral("profile"), QStringLiteral("recommended")},
                                                   {QStringLiteral("channel"), QStringLiteral("stable")},
                                                   {QStringLiteral("mirror"), QStringLiteral("automatic")},
                                                   {QStringLiteral("components"), QVariantList{}},
                                                   {QStringLiteral("applications"), QVariantList{}}}},
        {QStringLiteral("disk"), QVariantMap{{QStringLiteral("mode"), QStringLiteral("erase")},
                                             {QStringLiteral("filesystem"), QStringLiteral("btrfs")},
                                             {QStringLiteral("swap"), QStringLiteral("zram")},
                                             {QStringLiteral("separateHome"), false},
                                             {QStringLiteral("rootSizeGiB"), 32}}},
        {QStringLiteral("user"), QVariantMap{{QStringLiteral("automaticLogin"), false}}}
    };
    m_hardwareSummary = tr("Automatic PCI detection will select graphics drivers.");
    buildUiLanguages();
    buildSystemLocales();
    buildCountries();
    buildTimeZones();
    loadRegionPresets();
    // UTC is a safe persisted fallback, but when the Live environment itself
    // has a real geographic zone use it as the initial map selection. This is
    // not geolocation and performs no network request.
    const QString detectedTimeZone = QString::fromUtf8(QTimeZone::systemTimeZoneId());
    const bool canVisualizeDetectedZone = std::any_of(m_timeZones.cbegin(), m_timeZones.cend(),
        [&detectedTimeZone](const QVariant &entry) {
            return entry.toMap().value(QStringLiteral("id")).toString() == detectedTimeZone;
        });
    if (canVisualizeDetectedZone) {
        QVariantMap locale = section(QStringLiteral("locale"));
        locale.insert(QStringLiteral("timezone"), detectedTimeZone);
        m_selections.insert(QStringLiteral("locale"), locale);
    }
    buildKeyboardLayouts();
    loadSoftwareCatalog();
    detectNetwork();
    refreshNetworkHandoff();
    refreshDisks();
    detectHardware();
}

QVariantMap InstallerController::section(const QString &name) const
{
    return m_selections.value(name).toMap();
}

void InstallerController::writeSelection(const QString &sectionName, const QString &key, const QVariant &value)
{
    if (m_installationState == QStringLiteral("running"))
        return;
    QVariant normalizedValue = value;
    const bool isSoftwareList = sectionName == QStringLiteral("software")
                                && (key == QStringLiteral("components")
                                    || key == QStringLiteral("applications"));
    if (isSoftwareList) {
        // QML passes a JavaScript Array through a generic QVariant as a
        // QJSValue. QJsonObject does not serialize that wrapper as an array,
        // so persist the concrete QVariantList at this native boundary.
        if (normalizedValue.metaType() == QMetaType::fromType<QJSValue>()) {
            const QJSValue scriptValue = normalizedValue.value<QJSValue>();
            if (!scriptValue.isArray()) {
                setError(tr("The selected software list is invalid. Go back and choose the components again."));
                return;
            }
            normalizedValue = scriptValue.toVariant(QJSValue::ConvertJSObjects);
        }
        if (normalizedValue.metaType() != QMetaType::fromType<QVariantList>()) {
            setError(tr("The selected software list is invalid. Go back and choose the components again."));
            return;
        }
        const QVariantList entries = normalizedValue.toList();
        for (const QVariant &entry : entries) {
            if (entry.metaType() != QMetaType::fromType<QString>()
                || entry.toString().trimmed().isEmpty()) {
                setError(tr("The selected software list is invalid. Go back and choose the components again."));
                return;
            }
        }
        normalizedValue = entries;
    }
    QVariantMap data = section(sectionName);
    if (data.value(key) == normalizedValue)
        return;
    data.insert(key, normalizedValue);
    m_selections.insert(sectionName, data);
    ++m_planRevision;
    discardGeneratedPlan();
    if (m_preflightState != QStringLiteral("idle") || !m_installPlan.isEmpty()) {
        m_preflightState = QStringLiteral("idle");
        m_preflightMessage = tr("Choices changed. Prepare the installation plan again.");
        m_installPlan.clear();
        m_summaryConfirmed = false;
        m_confirmedPlanRevision = 0;
        emit preflightChanged();
    }
    emit selectionsChanged();
}

void InstallerController::discardGeneratedPlan()
{
    const QString directory = installerStateDirectory();
    QFile::remove(QDir(directory).absoluteFilePath(QStringLiteral("summary_confirmed")));
    QFile::remove(QDir(directory).absoluteFilePath(QStringLiteral("preflight_status.json")));
    // These are inputs to the destructive backend, not historical logs. A stale
    // asynchronous writer is drained before another preparation may start, and
    // its completion callback removes any files it recreated after invalidation.
    for (const QString &name : {QStringLiteral("config_manifest.json"),
                               QStringLiteral("credential-input.json"),
                               QStringLiteral("generated/install-plan.json"),
                               QStringLiteral("generated/user_configuration.json"),
                               QStringLiteral("generated/user_credentials.json"),
                               QStringLiteral("generated/network-handoff.nmconnection")})
        QFile::remove(QDir(directory).absoluteFilePath(name));
}

void InstallerController::discardAccountPasswordHash()
{
    // Account hashing is asynchronous.  A completion from an older save must
    // never supply credentials for a newer account selection.
    ++m_accountHashRevision;
    m_userPasswordHash.clear();
    m_rootPasswordHash.clear();
}

QString InstallerController::uiLanguage() const { return section(QStringLiteral("preferences")).value(QStringLiteral("uiLanguage")).toString(); }
QString InstallerController::systemLocale() const { return section(QStringLiteral("locale")).value(QStringLiteral("systemLocale")).toString(); }
QString InstallerController::formatCountry() const { return section(QStringLiteral("locale")).value(QStringLiteral("formatCountry")).toString(); }
QString InstallerController::formatLocale() const { return section(QStringLiteral("locale")).value(QStringLiteral("formatLocale")).toString(); }
QString InstallerController::timeZone() const { return section(QStringLiteral("locale")).value(QStringLiteral("timezone")).toString(); }
QString InstallerController::keyboardLayout() const { return section(QStringLiteral("locale")).value(QStringLiteral("keyboardLayout")).toString(); }
QVariantMap InstallerController::regionRecommendation() const
{
    const QString country = formatCountry();
    const QVariantMap preset = m_regionPresets.value(country);
    return {
        {QStringLiteral("country"), country},
        {QStringLiteral("systemLocale"), systemLocale()},
        {QStringLiteral("formatLocale"), formatLocale()},
        {QStringLiteral("timeZone"), timeZone()},
        {QStringLiteral("keyboardLayout"), keyboardLayout()},
        {QStringLiteral("automatic"), !section(QStringLiteral("locale")).value(QStringLiteral("manualSystemLocale")).toBool()
                                     && !section(QStringLiteral("locale")).value(QStringLiteral("manualFormatLocale")).toBool()
                                     && !section(QStringLiteral("locale")).value(QStringLiteral("manualTimezone")).toBool()
                                     && !section(QStringLiteral("locale")).value(QStringLiteral("manualKeyboardLayout")).toBool()},
        {QStringLiteral("hasPreset"), !preset.isEmpty()}
    };
}

QVariantList InstallerController::calendarCapabilities() const
{
    // The installer never contacts a calendar service.  These are the only
    // display preferences it can safely persist for the installed desktop.
    const QCalendar islamicCivil(QStringLiteral("islamic-civil"));
    const QString islamicState = islamicCivil.isValid() ? QStringLiteral("ready") : QStringLiteral("unavailable");
    const QString islamicDescription = islamicCivil.isValid()
        ? tr("Local Qt calendar display")
        : tr("This Qt runtime does not provide the Islamic Civil calendar");
    return {
        row({{"id", "none"}, {"name", tr("No secondary calendar")}, {"state", "ready"},
             {"description", tr("Gregorian calendar only")}}),
        row({{"id", "buddhist"}, {"name", tr("Buddhist Era")}, {"state", "ready"},
             {"description", tr("Local display only; no online request")}}),
        row({{"id", "islamic-civil"}, {"name", tr("Islamic Civil calendar")}, {"state", islamicState},
             {"description", islamicDescription}}),
        row({{"id", "hebcal"}, {"name", tr("Online Hebrew calendar data")}, {"state", "needs-online-setup"},
             {"description", tr("After installation, you can turn on public holiday data for the Hebrew calendar.")}})
    };
}
QString InstallerController::selectedDisk() const { return section(QStringLiteral("disk")).value(QStringLiteral("stableId")).toString(); }

bool InstallerController::networkHandoffEnabled() const
{
    return section(QStringLiteral("network")).value(QStringLiteral("handoffEnabled"), false).toBool()
           && m_networkHandoffState == QStringLiteral("ready");
}

void InstallerController::setUiLanguage(const QString &id)
{
    // The host ships reviewed catalogs only for English and Simplified
    // Chinese. Keep unknown command-line or test input on the English
    // fallback instead of storing an id that no selector can represent.
    const QString language = QLocale(id).language() == QLocale::Chinese
        ? QStringLiteral("zh_CN") : QStringLiteral("en");
    writeSelection(QStringLiteral("preferences"), QStringLiteral("uiLanguage"), language);
    if (!section(QStringLiteral("locale")).value(QStringLiteral("manualSystemLocale")).toBool())
        applyRegionPreset(formatCountry());
    loadSoftwareCatalog();
    emit localizedContentChanged();
    emit uiLanguageChanged();
}

void InstallerController::rebuildHardwareWarning()
{
    if (m_nvidiaFallback) {
        m_hardwareWarning = tr("An older or unclassified NVIDIA adapter was detected. MeoArch will use the Mesa/Nouveau-compatible fallback so installation can continue.");
    } else if (m_unknownGraphicsAdapters) {
        m_hardwareWarning = tr("One or more graphics adapters could not be classified. MeoArch will keep a generic Mesa-compatible path available instead of blocking installation.");
    } else {
        m_hardwareWarning.clear();
    }
}

void InstallerController::retranslateUserFacingState()
{
    // The selected language changes only this application's process locale.
    // Rebuilding these presentation values is read-only: it neither changes a
    // chosen disk nor writes the installation plan.
    if (!m_hardwareDetected)
        m_hardwareSummary = tr("Automatic PCI detection will select graphics drivers.");
    rebuildHardwareWarning();

    if (m_networkState == QStringLiteral("checking"))
        m_networkDetail = tr("Checking Internet access and required package sources…");
    else if (m_networkState == QStringLiteral("online"))
        m_networkDetail = tr("Internet access and the repository endpoint are reachable. Selected packages are verified when preparing the installation plan.");
    else if (m_networkState == QStringLiteral("repository"))
        m_networkDetail = tr("Internet access is working, but the MeoArch package source could not be verified. Try again later or check the repository configuration.");
    else if (m_networkState == QStringLiteral("portal"))
        m_networkDetail = tr("This network may require a sign-in page before installation can continue.");
    else if (m_networkState == QStringLiteral("offline"))
        m_networkDetail = tr("Internet access could not be verified. Check the connection and try again.");
    else if (m_networkState == QStringLiteral("no-interface"))
        m_networkDetail = tr("No active network interface was detected.");
    else
        m_networkDetail = tr("Network status is unavailable.");

    loadSoftwareCatalog();
    refreshNetworkHandoff();
    if (!m_diskDetecting)
        refreshDisks();
    emit hardwareChanged();
    emit networkStateChanged();
    emit localizedContentChanged();
}
void InstallerController::setSystemLocale(const QString &id)
{
    markLocaleOverride(QStringLiteral("manualSystemLocale"));
    writeSelection(QStringLiteral("locale"), QStringLiteral("systemLocale"), id);
    writeSelection(QStringLiteral("locale"), QStringLiteral("sysLanguage"), id.section(QLatin1Char('.'), 0, 0));
}
void InstallerController::setFormatLocale(const QString &id)
{
    if (!hasSystemLocale(id)) {
        setError(tr("That regional format is not available."));
        return;
    }
    markLocaleOverride(QStringLiteral("manualFormatLocale"));
    writeSelection(QStringLiteral("locale"), QStringLiteral("formatLocale"), id);
}
void InstallerController::setFormatCountry(const QString &alpha2)
{
    writeSelection(QStringLiteral("locale"), QStringLiteral("formatCountry"), alpha2);
    applyRegionPreset(alpha2);
}
void InstallerController::setTimeZone(const QString &id) { markLocaleOverride(QStringLiteral("manualTimezone")); writeSelection(QStringLiteral("locale"), QStringLiteral("timezone"), id); }
void InstallerController::setKeyboardLayout(const QString &id) { markLocaleOverride(QStringLiteral("manualKeyboardLayout")); writeSelection(QStringLiteral("locale"), QStringLiteral("keyboardLayout"), id); }
void InstallerController::setSecondaryCalendar(const QString &id)
{
    const QStringList allowed{QStringLiteral("none"), QStringLiteral("buddhist"), QStringLiteral("islamic-civil"), QStringLiteral("hebcal")};
    if (!allowed.contains(id)) {
        setError(tr("That calendar is not available."));
        return;
    }
    writeSelection(QStringLiteral("preferences"), QStringLiteral("secondaryCalendar"), id);
    if (id != QStringLiteral("hebcal"))
        writeSelection(QStringLiteral("preferences"), QStringLiteral("hebcalEnabled"), false);
}
void InstallerController::setHebcalEnabled(const bool enabled)
{
    if (section(QStringLiteral("preferences")).value(QStringLiteral("secondaryCalendar")).toString() != QStringLiteral("hebcal")) {
        setError(tr("Choose the Hebrew calendar before enabling online data."));
        return;
    }
    writeSelection(QStringLiteral("preferences"), QStringLiteral("hebcalEnabled"), enabled);
}
void InstallerController::useRegionRecommendations()
{
    for (const QString &key : {QStringLiteral("manualSystemLocale"), QStringLiteral("manualFormatLocale"),
                               QStringLiteral("manualTimezone"), QStringLiteral("manualKeyboardLayout")})
        writeSelection(QStringLiteral("locale"), key, false);
    applyRegionPreset(formatCountry());
}
void InstallerController::setNetworkHandoffEnabled(const bool enabled)
{
    if (enabled && m_networkHandoffState != QStringLiteral("ready")) {
        setError(m_networkHandoffMessage);
        return;
    }
    writeSelection(QStringLiteral("network"), QStringLiteral("handoffEnabled"), enabled);
    emit networkHandoffChanged();
}

void InstallerController::disableNetworkHandoff()
{
    // Network transfer is privacy-sensitive and opt-in. If a previously
    // selected profile becomes unavailable, clear that explicit choice rather
    // than carrying stale credentials into plan generation.
    if (section(QStringLiteral("network")).value(QStringLiteral("handoffEnabled"), false).toBool())
        writeSelection(QStringLiteral("network"), QStringLiteral("handoffEnabled"), false);
}
void InstallerController::setSelectedDisk(const QString &id)
{
    for (const QVariant &entry : m_disks) {
        const QVariantMap disk = entry.toMap();
        if (disk.value(QStringLiteral("id")).toString() == id) {
            if (!disk.value(QStringLiteral("eligible")).toBool()) {
                setError(disk.value(QStringLiteral("unavailableReason")).toString());
                return;
            }
            writeSelection(QStringLiteral("disk"), QStringLiteral("stableId"), id);
            writeSelection(QStringLiteral("disk"), QStringLiteral("sizeBytes"),
                           disk.value(QStringLiteral("sizeBytes")));
            writeSelection(QStringLiteral("disk"), QStringLiteral("devicePath"),
                           disk.value(QStringLiteral("devicePath")));
            writeSelection(QStringLiteral("disk"), QStringLiteral("serial"),
                           disk.value(QStringLiteral("serial")));
            writeSelection(QStringLiteral("disk"), QStringLiteral("wwn"),
                           disk.value(QStringLiteral("wwn")));
            writeSelection(QStringLiteral("disk"), QStringLiteral("logicalSectorSize"),
                           disk.value(QStringLiteral("logicalSectorSize")));
            writeSelection(QStringLiteral("disk"), QStringLiteral("targetPartition"), QVariantMap{});
            writeSelection(QStringLiteral("disk"), QStringLiteral("efiPartition"), QVariantMap{});
            setError({});
            break;
        }
    }
}

void InstallerController::selectExistingPartition(const QString &diskId, const QString &partitionPath)
{
    for (const QVariant &entry : m_disks) {
        const QVariantMap disk = entry.toMap();
        if (disk.value(QStringLiteral("id")).toString() != diskId)
            continue;
        if (!disk.value(QStringLiteral("partitionInstallEligible")).toBool()) {
            setError(disk.value(QStringLiteral("partitionUnavailableReason")).toString());
            return;
        }
        QVariantMap root;
        QVariantMap efi;
        for (const QVariant &partitionEntry : disk.value(QStringLiteral("partitions")).toList()) {
            const QVariantMap partition = partitionEntry.toMap();
            if (partition.value(QStringLiteral("path")).toString() == partitionPath)
                root = partition;
            if (partition.value(QStringLiteral("eligibleEfi")).toBool() && efi.isEmpty())
                efi = partition;
        }
        if (root.isEmpty() || !root.value(QStringLiteral("eligibleRoot")).toBool()) {
            setError(tr("That partition cannot be used as the Meo root partition."));
            return;
        }
        if (efi.isEmpty()) {
            setError(tr("This disk needs a supported FAT EFI System Partition of at least 512 MiB. No partition will be changed."));
            return;
        }
        writeSelection(QStringLiteral("disk"), QStringLiteral("stableId"), diskId);
        writeSelection(QStringLiteral("disk"), QStringLiteral("sizeBytes"), disk.value(QStringLiteral("sizeBytes")));
        writeSelection(QStringLiteral("disk"), QStringLiteral("devicePath"), disk.value(QStringLiteral("devicePath")));
        writeSelection(QStringLiteral("disk"), QStringLiteral("serial"), disk.value(QStringLiteral("serial")));
        writeSelection(QStringLiteral("disk"), QStringLiteral("wwn"), disk.value(QStringLiteral("wwn")));
        writeSelection(QStringLiteral("disk"), QStringLiteral("logicalSectorSize"),
                       disk.value(QStringLiteral("logicalSectorSize")));
        writeSelection(QStringLiteral("disk"), QStringLiteral("targetPartition"), root);
        writeSelection(QStringLiteral("disk"), QStringLiteral("efiPartition"), efi);
        writeSelection(QStringLiteral("disk"), QStringLiteral("mode"), QStringLiteral("partition"));
        setError({});
        return;
    }
    setError(tr("The selected disk is no longer available. Refresh the disk list."));
}
void InstallerController::setSelection(const QString &s, const QString &key, const QVariant &value) { writeSelection(s, key, value); }
QVariant InstallerController::selection(const QString &s, const QString &key, const QVariant &fallback) const { return section(s).value(key, fallback); }

void InstallerController::loadSoftwareCatalog()
{
    m_softwareCatalog.clear();
    QFile file(QDir(sourceRoot()).absoluteFilePath(QStringLiteral("data/application-catalog.json")));
    if (!file.open(QIODevice::ReadOnly))
        return;
    QJsonParseError parseError;
    const QJsonObject root = QJsonDocument::fromJson(file.readAll(), &parseError).object();
    if (parseError.error != QJsonParseError::NoError || root.value(QStringLiteral("schemaVersion")).toInt() != 1)
        return;
    for (const QJsonValue &value : root.value(QStringLiteral("applications")).toArray()) {
        const QJsonObject application = value.toObject();
        const QJsonObject installer = application.value(QStringLiteral("installer")).toObject();
        if (installer.value(QStringLiteral("source")).toString() != QStringLiteral("arch-official"))
            continue;
        const QJsonObject translations = application.value(QStringLiteral("translations")).toObject();
        const QJsonObject localized = translations.value(uiLanguage()).toObject();
        m_softwareCatalog.append(QVariantMap{
            {QStringLiteral("id"), application.value(QStringLiteral("id")).toString()},
            {QStringLiteral("name"), localized.value(QStringLiteral("name")).toString(application.value(QStringLiteral("name")).toString())},
            {QStringLiteral("summary"), localized.value(QStringLiteral("summary")).toString(application.value(QStringLiteral("summary")).toString())},
            {QStringLiteral("categoryId"), application.value(QStringLiteral("categoryId")).toString(application.value(QStringLiteral("category")).toString().toLower())},
            {QStringLiteral("category"), localized.value(QStringLiteral("category")).toString(application.value(QStringLiteral("category")).toString())},
            {QStringLiteral("package"), installer.value(QStringLiteral("package")).toString()},
            {QStringLiteral("tier"), installer.value(QStringLiteral("tier")).toString()},
            {QStringLiteral("profiles"), installer.value(QStringLiteral("profiles")).toArray().toVariantList()},
        });
    }
}

void InstallerController::buildUiLanguages()
{
    // UI language is deliberately independent from the locale written to the
    // installed system.  These are the two translations shipped and checked
    // with the installer; do not advertise a language merely because a system
    // locale happens to exist.
    m_uiLanguages = {
        row({{"id", "en"}, {"nativeName", "English"}, {"englishName", "English"}, {"fontFallback", "Roboto"}}),
        row({{"id", "zh_CN"}, {"nativeName", "简体中文"}, {"englishName", "Chinese (Simplified)"}, {"fontFallback", "Noto Sans CJK SC"}})
    };
}

void InstallerController::buildSystemLocales()
{
    QSet<QString> seen;
    QFile file(QStringLiteral("/usr/share/i18n/SUPPORTED"));
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QTextStream stream(&file);
        while (!stream.atEnd()) {
            const QString id = utf8LocaleId(stream.readLine());
            if (id.isEmpty() || !id.contains(QStringLiteral("UTF-8"), Qt::CaseInsensitive) || seen.contains(id))
                continue;
            seen.insert(id);
            const QLocale locale(id.section(QLatin1Char('.'), 0, 0));
            const QString native = locale.nativeLanguageName();
            const QString localized = QLocale::languageToString(locale.language());
            m_systemLocales.append(row({{"id", id}, {"nativeName", native.isEmpty() ? localized : native},
                                        {"localizedName", localized}, {"code", id}}));
        }
    }
    if (m_systemLocales.isEmpty()) {
        const auto locales = QLocale::matchingLocales(QLocale::AnyLanguage, QLocale::AnyScript, QLocale::AnyTerritory);
        for (const QLocale &locale : locales) {
            if (locale.territory() == QLocale::AnyTerritory)
                continue;
            QString id = locale.name() + QStringLiteral(".UTF-8");
            if (seen.contains(id))
                continue;
            seen.insert(id);
            m_systemLocales.append(row({{"id", id}, {"nativeName", locale.nativeLanguageName()},
                                        {"localizedName", QLocale::languageToString(locale.language())}, {"code", id}}));
        }
    }
    const QCollator collator;
    std::sort(m_systemLocales.begin(), m_systemLocales.end(), [&collator](const QVariant &a, const QVariant &b) {
        return collator.compare(
                   a.toMap().value(QStringLiteral("nativeName")).toString(),
                   b.toMap().value(QStringLiteral("nativeName")).toString()) < 0;
    });
}

void InstallerController::buildCountries()
{
    QFile file(QStringLiteral("/usr/share/iso-codes/json/iso_3166-1.json"));
    if (file.open(QIODevice::ReadOnly)) {
        const QJsonArray entries = QJsonDocument::fromJson(file.readAll()).object().value(QStringLiteral("3166-1")).toArray();
        for (const QJsonValue &value : entries) {
            const QJsonObject object = value.toObject();
            m_countries.append(row({{"alpha2", object.value(QStringLiteral("alpha_2")).toString()},
                                    {"alpha3", object.value(QStringLiteral("alpha_3")).toString()},
                                    {"name", object.value(QStringLiteral("name")).toString()},
                                    {"englishName", object.value(QStringLiteral("name")).toString()}}));
        }
    }
    if (m_countries.isEmpty()) {
        QSet<QString> seen;
        for (const QLocale &locale : QLocale::matchingLocales(QLocale::AnyLanguage, QLocale::AnyScript, QLocale::AnyTerritory)) {
            const QString alpha2 = QLocale::territoryToCode(locale.territory());
            if (alpha2.size() != 2 || seen.contains(alpha2))
                continue;
            seen.insert(alpha2);
            m_countries.append(row({{"alpha2", alpha2}, {"alpha3", ""},
                                    {"name", QLocale::territoryToString(locale.territory())},
                                    {"englishName", QLocale::territoryToString(locale.territory())}}));
        }
    }
    const QCollator collator;
    std::sort(m_countries.begin(), m_countries.end(), [&collator](const QVariant &a, const QVariant &b) {
        return collator.compare(
                   a.toMap().value(QStringLiteral("name")).toString(),
                   b.toMap().value(QStringLiteral("name")).toString()) < 0;
    });
}

void InstallerController::buildTimeZones()
{
    const QDateTime now = QDateTime::currentDateTimeUtc();
    QString path = QStringLiteral("/usr/share/zoneinfo/zone1970.tab");
    if (!QFileInfo::exists(path))
        path = QStringLiteral("/usr/share/zoneinfo/zone.tab");
    QFile file(path);
    QSet<QString> seen;
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QTextStream stream(&file);
        while (!stream.atEnd()) {
            const QString line = stream.readLine();
            if (line.startsWith(QLatin1Char('#')) || line.trimmed().isEmpty())
                continue;
            const QStringList columns = line.split(QLatin1Char('\t'));
            if (columns.size() < 3 || seen.contains(columns.at(2)))
                continue;
            seen.insert(columns.at(2));
            const QString id = columns.at(2);
            const QTimeZone zone(id.toUtf8());
            const int offset = zone.offsetFromUtc(now);
            const QString sign = offset < 0 ? QStringLiteral("-") : QStringLiteral("+");
            const int absolute = qAbs(offset);
            const QString offsetText = QStringLiteral("UTC%1%2:%3").arg(sign)
                .arg(absolute / 3600, 2, 10, QLatin1Char('0')).arg((absolute % 3600) / 60, 2, 10, QLatin1Char('0'));
            const QString city = id.section(QLatin1Char('/'), -1).replace(QLatin1Char('_'), QLatin1Char(' '));
            m_timeZones.append(row({{"id", id}, {"continent", id.section(QLatin1Char('/'), 0, 0)},
                                    {"city", city}, {"countryCodes", columns.at(0)}, {"offset", offsetText},
                                    {"label", city + QStringLiteral(" · ") + offsetText}}));
        }
    }
    if (m_timeZones.isEmpty()) {
        for (const QByteArray &zoneId : QTimeZone::availableTimeZoneIds()) {
            const QString id = QString::fromUtf8(zoneId);
            if (id.startsWith(QStringLiteral("Etc/GMT")) || id.startsWith(QStringLiteral("posix/")) || id.startsWith(QStringLiteral("right/")) || !id.contains(QLatin1Char('/')))
                continue;
            const QTimeZone zone(zoneId);
            const int offset = zone.offsetFromUtc(now);
            const QString sign = offset < 0 ? QStringLiteral("-") : QStringLiteral("+");
            const int absolute = qAbs(offset);
            const QString offsetText = QStringLiteral("UTC%1%2:%3").arg(sign)
                .arg(absolute / 3600, 2, 10, QLatin1Char('0')).arg((absolute % 3600) / 60, 2, 10, QLatin1Char('0'));
            const QString city = id.section(QLatin1Char('/'), -1).replace(QLatin1Char('_'), QLatin1Char(' '));
            m_timeZones.append(row({{"id", id}, {"continent", id.section(QLatin1Char('/'), 0, 0)},
                                    {"city", city}, {"countryCodes", ""}, {"offset", offsetText},
                                    {"label", city + QStringLiteral(" · ") + offsetText}}));
        }
    }
    m_timeZones.prepend(row({{"id", "UTC"}, {"continent", "UTC"}, {"city", "UTC"},
                             {"countryCodes", ""}, {"offset", "UTC+00:00"}, {"label", "UTC · UTC+00:00"}}));
}

void InstallerController::buildKeyboardLayouts()
{
    static const QRegularExpression layoutRe(QStringLiteral("^\\s*(\\S+)\\s+(.+)$"));
    QFile file(QStringLiteral("/usr/share/X11/xkb/rules/evdev.lst"));
    bool inLayout = false;
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QTextStream stream(&file);
        while (!stream.atEnd()) {
            const QString line = stream.readLine();
            if (line.startsWith(QStringLiteral("! layout"))) { inLayout = true; continue; }
            if (inLayout && line.startsWith(QLatin1Char('!'))) break;
            if (!inLayout || line.trimmed().isEmpty()) continue;
            const auto match = layoutRe.match(line);
            if (match.hasMatch())
                m_keyboardLayouts.append(row({{"id", match.captured(1)}, {"name", match.captured(2).trimmed()}}));
        }
    }
    if (m_keyboardLayouts.isEmpty()) {
        m_keyboardLayouts = {row({{"id", "us"}, {"name", "English (US)"}}), row({{"id", "gb"}, {"name", "English (UK)"}}),
                             row({{"id", "jp"}, {"name", "Japanese"}}), row({{"id", "de"}, {"name", "German"}}),
                             row({{"id", "fr"}, {"name", "French"}}), row({{"id", "es"}, {"name", "Spanish"}})};
    }
}

void InstallerController::loadRegionPresets()
{
    QFile file(QDir(sourceRoot()).absoluteFilePath(QStringLiteral("data/region-presets.json")));
    if (!file.open(QIODevice::ReadOnly))
        return;
    QJsonParseError error;
    const QJsonObject root = QJsonDocument::fromJson(file.readAll(), &error).object();
    if (error.error != QJsonParseError::NoError || root.value(QStringLiteral("schemaVersion")).toInt() != 1)
        return;
    const QJsonObject presets = root.value(QStringLiteral("presets")).toObject();
    for (auto it = presets.begin(); it != presets.end(); ++it)
        m_regionPresets.insert(it.key(), it.value().toObject().toVariantMap());
}

bool InstallerController::hasSystemLocale(const QString &id) const
{
    return std::any_of(m_systemLocales.cbegin(), m_systemLocales.cend(), [&id](const QVariant &entry) {
        return entry.toMap().value(QStringLiteral("id")).toString() == id;
    });
}

void InstallerController::markLocaleOverride(const QString &key)
{
    if (!section(QStringLiteral("locale")).value(key).toBool())
        writeSelection(QStringLiteral("locale"), key, true);
}

void InstallerController::applyRegionPreset(const QString &alpha2)
{
    const QVariantMap preset = m_regionPresets.value(alpha2);
    QVariantMap locale = section(QStringLiteral("locale"));
    const auto preferred = [&preset, this](const QString &key) {
        QString value = preset.value(key).toString();
        const QVariantMap byUiLanguage = preset.value(key + QStringLiteral("ByUiLanguage")).toMap();
        if (!byUiLanguage.isEmpty())
            value = byUiLanguage.value(uiLanguage(), byUiLanguage.value(QStringLiteral("en"))).toString();
        return value;
    };

    QString system = preferred(QStringLiteral("systemLocale"));
    if (system.isEmpty()) {
        const QString candidate = systemLocale().section(QLatin1Char('_'), 0, 0) + QLatin1Char('_') + alpha2 + QStringLiteral(".UTF-8");
        system = hasSystemLocale(candidate) ? candidate : systemLocale();
    }
    QString format = preferred(QStringLiteral("formatLocale"));
    if (format.isEmpty())
        format = system;
    const QString zone = preferred(QStringLiteral("timeZone"));
    const QString keyboard = preferred(QStringLiteral("keyboardLayout"));

    if (!locale.value(QStringLiteral("manualSystemLocale")).toBool() && hasSystemLocale(system)) {
        writeSelection(QStringLiteral("locale"), QStringLiteral("systemLocale"), system);
        writeSelection(QStringLiteral("locale"), QStringLiteral("sysLanguage"), system.section(QLatin1Char('.'), 0, 0));
    }
    if (!locale.value(QStringLiteral("manualFormatLocale")).toBool() && hasSystemLocale(format))
        writeSelection(QStringLiteral("locale"), QStringLiteral("formatLocale"), format);
    if (!locale.value(QStringLiteral("manualTimezone")).toBool() && !zone.isEmpty())
        writeSelection(QStringLiteral("locale"), QStringLiteral("timezone"), zone);
    if (!locale.value(QStringLiteral("manualKeyboardLayout")).toBool() && !keyboard.isEmpty())
        writeSelection(QStringLiteral("locale"), QStringLiteral("keyboardLayout"), keyboard);
}

void InstallerController::detectNetwork()
{
    ++m_connectivityGeneration;
    if (m_connectivityReply) {
        m_connectivityReply->abort();
        m_connectivityReply->deleteLater();
        m_connectivityReply = nullptr;
    }

    bool hasActiveInterface = false;
    for (const QNetworkInterface &interface : QNetworkInterface::allInterfaces()) {
        const auto flags = interface.flags();
        if (flags.testFlag(QNetworkInterface::IsUp)
            && flags.testFlag(QNetworkInterface::IsRunning)
            && !flags.testFlag(QNetworkInterface::IsLoopBack)) {
            hasActiveInterface = true;
            break;
        }
    }

    if (!hasActiveInterface) {
        m_networkState = QStringLiteral("no-interface");
        m_networkDetail = tr("No active network interface was detected.");
        emit networkStateChanged();
        refreshNetworkHandoff();
        return;
    }

    m_networkState = QStringLiteral("checking");
    m_networkDetail = tr("Checking Internet access…");
    emit networkStateChanged();

    const quint64 generation = m_connectivityGeneration;

    auto checkRepository = [this, generation] {
        if (generation != m_connectivityGeneration)
            return;

        m_networkDetail = tr("Internet access is working. Checking the MeoArch package source…");
        emit networkStateChanged();

        QNetworkRequest request(QUrl(QStringLiteral("https://packages.meoarch.org/meo/os/x86_64/meo.db")));
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                             QNetworkRequest::NoLessSafeRedirectPolicy);
        request.setHeader(QNetworkRequest::UserAgentHeader,
                          QStringLiteral("MeoArch-Installer-Connectivity/3"));
        request.setRawHeader("Range", "bytes=0-0");

        QNetworkReply *reply = m_connectivityManager->get(request);
        m_connectivityReply = reply;
        QTimer::singleShot(10000, reply, [reply] {
            if (reply->isRunning())
                reply->abort();
        });

        connect(reply, &QNetworkReply::finished, this, [this, reply, generation] {
            if (generation != m_connectivityGeneration) {
                reply->deleteLater();
                return;
            }

            const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            if (reply->error() == QNetworkReply::NoError && status >= 200 && status < 300) {
                m_networkState = QStringLiteral("online");
                m_networkDetail = tr("Internet access and the repository endpoint are reachable. Selected packages are verified when preparing the installation plan.");
            } else {
                // The independent Arch probe already succeeded. A failure here
                // is a repository/CDN problem, not proof that the user's
                // Internet connection is offline.
                m_networkState = QStringLiteral("repository");
                m_networkDetail = tr("Internet access is working, but the MeoArch package source could not be verified. Try again later or check the repository configuration.");
            }

            m_connectivityReply = nullptr;
            emit networkStateChanged();
            refreshNetworkHandoff();
            reply->deleteLater();
        });
    };

    // Verify general Internet reachability independently from Meo infrastructure.
    // A one-byte GET avoids relying on HEAD behavior at mirrors and CDNs.
    QNetworkRequest internetRequest(QUrl(QStringLiteral(
        "https://geo.mirror.pkgbuild.com/core/os/x86_64/core.db")));
    internetRequest.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                                 QNetworkRequest::NoLessSafeRedirectPolicy);
    internetRequest.setHeader(QNetworkRequest::UserAgentHeader,
                              QStringLiteral("MeoArch-Installer-Connectivity/3"));
    internetRequest.setRawHeader("Range", "bytes=0-0");

    QNetworkReply *internetReply = m_connectivityManager->get(internetRequest);
    m_connectivityReply = internetReply;
    QTimer::singleShot(10000, internetReply, [internetReply] {
        if (internetReply->isRunning())
            internetReply->abort();
    });

    connect(internetReply, &QNetworkReply::finished, this,
            [this, internetReply, generation, checkRepository] {
        if (generation != m_connectivityGeneration) {
            internetReply->deleteLater();
            return;
        }

        const int status = internetReply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool internetReady = internetReply->error() == QNetworkReply::NoError
                                   && status >= 200 && status < 300;
        m_connectivityReply = nullptr;
        internetReply->deleteLater();

        if (!internetReady) {
            m_networkState = QStringLiteral("offline");
            m_networkDetail = tr("Internet access could not be verified. Check the connection and try again.");
            emit networkStateChanged();
            refreshNetworkHandoff();
            return;
        }

        checkRepository();
    });
}

void InstallerController::retryNetwork()
{
    detectNetwork();
}

void InstallerController::runDiagnosticCommand(const QString &command)
{
    if (!m_diagnosticConsoleAvailable) {
        setError(tr("The embedded diagnostic console is not available in this Live image."));
        return;
    }
    if (!m_terminalSession->running() && !m_terminalSession->start()) {
        setError(tr("The embedded diagnostic console could not start a Live-user shell."));
        return;
    }
    if (!command.isEmpty())
        m_terminalSession->write(command + QLatin1Char('\n'));
}

void InstallerController::clearDiagnosticConsole()
{
    m_terminalSession->clear();
}

bool InstallerController::diagnosticConsoleRunning() const
{
    return m_terminalSession && m_terminalSession->running();
}

QString InstallerController::diagnosticConsoleOutput() const
{
    return m_terminalSession ? m_terminalSession->output() : QString();
}

void InstallerController::writeDiagnosticInput(const QString &text)
{
    if (m_terminalSession)
        m_terminalSession->write(text);
}

void InstallerController::interruptDiagnosticConsole()
{
    if (m_terminalSession)
        m_terminalSession->sendInterrupt();
}

void InstallerController::resizeDiagnosticConsole(int columns, int rows)
{
    if (m_terminalSession)
        m_terminalSession->resize(columns, rows);
}


void InstallerController::refreshNetworkHandoff()
{
    const quint64 generation = ++m_networkHandoffGeneration;
    m_networkHandoffSource.clear();
    m_networkHandoffKind.clear();
    if (m_networkState != QStringLiteral("online")
        && m_networkState != QStringLiteral("repository")) {
        // The presentation getter makes an unavailable profile look disabled,
        // but installation consumes the persisted value directly. Clear the
        // default here too so an offline or portal-only Live session cannot
        // reach plan generation with a hidden, stale handoff request.
        disableNetworkHandoff();
        m_networkHandoffState = QStringLiteral("unavailable");
        m_networkHandoffMessage = tr("Connect to the Internet before this network can be remembered after installation.");
        emit networkHandoffChanged();
        return;
    }
    auto *process = new QProcess(this);
    connect(process, &QProcess::finished, this, [this, process, generation](int exitCode, QProcess::ExitStatus status) {
        const QString output = QString::fromUtf8(process->readAllStandardOutput()).trimmed();
        process->deleteLater();
        if (generation != m_networkHandoffGeneration)
            return;
        if (status != QProcess::NormalExit || exitCode != 0 || output.isEmpty()) {
            disableNetworkHandoff();
            m_networkHandoffState = QStringLiteral("unsupported");
            m_networkHandoffMessage = tr("The active network cannot be safely transferred. Reconnect after installation.");
            emit networkHandoffChanged();
            return;
        }
        QStringList fields;
        const QStringList activeLines = output.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        for (const QString &line : activeLines) {
            const QStringList candidate = line.split(QLatin1Char(':'));
            if (candidate.size() == 3
                && (candidate.at(2) == QStringLiteral("802-11-wireless")
                    || candidate.at(2) == QStringLiteral("802-3-ethernet"))) {
                fields = candidate;
                // Prefer Wi-Fi when both Wi-Fi and Ethernet are active because
                // its saved secret is the profile users are most likely to
                // need after installation.
                if (candidate.at(2) == QStringLiteral("802-11-wireless"))
                    break;
            }
        }
        if (fields.size() != 3) {
            disableNetworkHandoff();
            m_networkHandoffState = QStringLiteral("unsupported");
            m_networkHandoffMessage = tr("VPN, enterprise Wi-Fi, and advanced network profiles must be configured after installation.");
            emit networkHandoffChanged();
            return;
        }
        const QString source = fields.at(1);
        const QString prefix = QStringLiteral("/etc/NetworkManager/system-connections/");
        const QFileInfo info(source);
        if (!source.startsWith(prefix) || !info.isFile() || info.isSymLink() || !info.isReadable()) {
            disableNetworkHandoff();
            m_networkHandoffState = QStringLiteral("unsupported");
            m_networkHandoffMessage = tr("This NetworkManager profile is temporary or protected by another credential service.");
            emit networkHandoffChanged();
            return;
        }
        if (!isSupportedNetworkHandoffProfile(source, fields.at(2))) {
            disableNetworkHandoff();
            m_networkHandoffState = QStringLiteral("unsupported");
            m_networkHandoffMessage = tr("Only DHCP Ethernet, open Wi-Fi, WPA2/WPA3, and OWE can be remembered. Configure enterprise Wi-Fi, VPN, or static networking after installation.");
            emit networkHandoffChanged();
            return;
        }
        m_networkHandoffSource = source;
        m_networkHandoffKind = fields.at(2);
        m_networkHandoffState = QStringLiteral("ready");
        m_networkHandoffMessage = tr("This current network can be remembered after installation. Only this NetworkManager profile will be copied.");
        emit networkHandoffChanged();
    });
    connect(process, &QProcess::errorOccurred, this, [this, process, generation](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        process->deleteLater();
        if (generation != m_networkHandoffGeneration)
            return;
        disableNetworkHandoff();
        m_networkHandoffState = QStringLiteral("unsupported");
        m_networkHandoffMessage = tr("Network profile detection could not start. The network will not be copied, but installation can continue.");
        emit networkHandoffChanged();
    });
    process->start(QStringLiteral("/usr/bin/timeout"),
                   {QStringLiteral("--signal=TERM"), QStringLiteral("--kill-after=2s"), QStringLiteral("10s"),
                    QStringLiteral("nmcli"), QStringLiteral("--terse"), QStringLiteral("--escape"), QStringLiteral("no"),
                    QStringLiteral("--fields"), QStringLiteral("UUID,FILENAME,TYPE"),
                    QStringLiteral("connection"), QStringLiteral("show"), QStringLiteral("--active")});
}

bool InstallerController::stageNetworkHandoff()
{
    const QString stateDirectory = QDir(installerStateDirectory()).absoluteFilePath(QStringLiteral("generated"));
    const QString staged = QDir(stateDirectory).absoluteFilePath(QStringLiteral("network-handoff.nmconnection"));
    QFile::remove(staged);
    if (!section(QStringLiteral("network")).value(QStringLiteral("handoffEnabled"), false).toBool())
        return true;

    auto skipOptionalHandoff = [this, &staged](const QString &message) {
        QFile::remove(staged);
        disableNetworkHandoff();
        m_networkHandoffState = QStringLiteral("unsupported");
        m_networkHandoffMessage = message;
        emit networkHandoffChanged();
        return true;
    };

    if (m_networkHandoffState != QStringLiteral("ready") || m_networkHandoffSource.isEmpty())
        return skipOptionalHandoff(
            tr("The network changed, so it will not be copied to the installed system. Installation can continue."));

    if (!QDir().mkpath(stateDirectory))
        return skipOptionalHandoff(
            tr("The network profile could not be staged. It will not be copied, but installation can continue."));

    if (!QFile::copy(m_networkHandoffSource, staged))
        return skipOptionalHandoff(
            tr("The network profile could not be copied. It will not be remembered, but installation can continue."));

    QFile handoff(staged);
    if (!handoff.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner))
        return skipOptionalHandoff(
            tr("The copied network profile could not be protected safely. It was discarded and installation can continue."));

    return true;
}

void InstallerController::detectHardware()
{
    if (m_hardwareDetecting)
        return;
    m_hardwareDetected = false;
    m_nvidiaFallback = false;
    m_unknownGraphicsAdapters = false;
    m_hardwareWarning.clear();
    m_hardwareSummary = tr("Generic graphics fallback · Mesa-compatible stack");
#ifdef Q_OS_LINUX
    const QString detector = QDir(sourceRoot()).absoluteFilePath(QStringLiteral("backend/hardware.py"));
    if (!QFileInfo::exists(detector)) {
        emit hardwareChanged();
        return;
    }

    m_hardwareDetecting = true;
    emit hardwareChanged();
    auto *process = new QProcess(this);

    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || !m_hardwareDetecting)
            return;
        m_hardwareDetecting = false;
        m_hardwareDetected = false;
        m_hardwareSummary = tr("Graphics detector unavailable · generic Mesa fallback will be used");
        process->deleteLater();
        emit hardwareChanged();
    });

    connect(process, &QProcess::finished, this, [this, process](int exitCode, QProcess::ExitStatus status) {
        if (!m_hardwareDetecting) {
            process->deleteLater();
            return;
        }

        m_hardwareDetecting = false;
        if (status == QProcess::NormalExit && exitCode == 0) {
            QJsonParseError parseError;
            const QJsonDocument document = QJsonDocument::fromJson(
                process->readAllStandardOutput(), &parseError);
            if (parseError.error == QJsonParseError::NoError && document.isObject()) {
                const QJsonObject result = document.object();
                const QJsonArray packages = result.value(QStringLiteral("packages")).toArray();
                QStringList names;
                for (const QJsonValue &package : packages) {
                    const QString name = package.toString().trimmed();
                    if (!name.isEmpty())
                        names.append(name);
                }
                const QString summary = result.value(QStringLiteral("summary")).toString().trimmed();
                m_hardwareDetected = result.value(QStringLiteral("detected")).toBool(false);
                m_nvidiaFallback = result.value(QStringLiteral("nvidiaFallback")).toBool(false);
                m_unknownGraphicsAdapters = !result.value(QStringLiteral("unknownAdapters")).toArray().isEmpty();
                rebuildHardwareWarning();
                if (!summary.isEmpty())
                    m_hardwareSummary = summary.toUpper()
                                       + (names.isEmpty() ? QString()
                                                          : QStringLiteral(" · ") + names.join(QStringLiteral(", ")));
            }
        }
        if (m_hardwareSummary.isEmpty())
            m_hardwareSummary = tr("Graphics detection was inconclusive · generic Mesa fallback will be used");
        process->deleteLater();
        emit hardwareChanged();
    });

    // Hardware detection is advisory. A broken sysfs/lspci path must never
    // leave the wizard permanently busy or block a valid installation.
    QTimer::singleShot(8000, process, [this, process] {
        if (process->state() == QProcess::NotRunning)
            return;
        m_hardwareDetecting = false;
        m_hardwareDetected = false;
        m_hardwareSummary = tr("Graphics detection timed out · generic Mesa fallback will be used");
        process->kill();
        emit hardwareChanged();
    });
    process->start(QStringLiteral("python3"), {detector});
#else
    emit hardwareChanged();
#endif
}

void InstallerController::refreshDisks()
{
    if (m_diskDetecting)
        return;

    m_diskDetecting = true;
    m_disks.clear();
    emit diskDetectionChanged();
    emit disksChanged();
#ifdef Q_OS_LINUX
    auto *process = new QProcess(this);
    connect(process, &QProcess::finished, this, [this, process](int exitCode, QProcess::ExitStatus status) {
        if (status != QProcess::NormalExit || exitCode != 0) {
            if (exitCode == 124 || exitCode == 137)
                setError(tr("Disk scan timed out. Check connected storage and rescan."));
            else
                setError(tr("Disk detection failed. No disk can be selected until the scan succeeds."));
            emit disksChanged();
        } else {
            parseDisks(process->readAllStandardOutput());
        }
        m_diskDetecting = false;
        emit diskDetectionChanged();
        process->deleteLater();
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || !m_diskDetecting)
            return;
        setError(tr("Disk detection helper could not start. Check the Live system and rescan."));
        emit disksChanged();
        m_diskDetecting = false;
        emit diskDetectionChanged();
        process->deleteLater();
    });
    process->start(QStringLiteral("/usr/bin/timeout"),
                   {QStringLiteral("--signal=TERM"), QStringLiteral("--kill-after=2s"), QStringLiteral("15s"),
                    QStringLiteral("lsblk"), QStringLiteral("-J"), QStringLiteral("-b"), QStringLiteral("-o"),
                    QStringLiteral("NAME,PATH,MODEL,SERIAL,WWN,SIZE,TYPE,RO,ROTA,RM,HOTPLUG,TRAN,MOUNTPOINTS,FSTYPE,PARTTYPE,PKNAME,START,PARTN,LOG-SEC,LABEL")});
#else
    setError(tr("Disk detection is only available in the Linux installer environment."));
    emit disksChanged();
    m_diskDetecting = false;
    emit diskDetectionChanged();
#endif
}

void InstallerController::parseDisks(const QByteArray &payload)
{
    const QJsonDocument document = QJsonDocument::fromJson(payload);
    if (!document.isObject()) {
        setError(tr("Disk detection returned invalid data."));
        emit disksChanged();
        return;
    }
    const QJsonArray devices = document.object().value(QStringLiteral("blockdevices")).toArray();
    QString runningSource;
    if (QFile file(QStringLiteral("/proc/self/mountinfo")); file.open(QIODevice::ReadOnly | QIODevice::Text))
        runningSource = QString::fromUtf8(file.readAll());
    for (const QJsonValue &value : devices) {
        const QJsonObject d = value.toObject();
        if (d.value(QStringLiteral("type")).toString() != QStringLiteral("disk")) continue;
        const QString name = d.value(QStringLiteral("name")).toString();
        if (name == QStringLiteral("zram0"))
            continue;
        const QString devicePath = d.value(QStringLiteral("path")).toString(
            QStringLiteral("/dev/") + name);
        QString stableId = devicePath;
        const QDir byId(QStringLiteral("/dev/disk/by-id"));
        for (const QFileInfo &entry : byId.entryInfoList(QDir::System | QDir::Files | QDir::NoDotAndDotDot)) {
            if (entry.symLinkTarget().endsWith(QLatin1Char('/') + name)) { stableId = entry.absoluteFilePath(); break; }
        }
        const qint64 size = d.value(QStringLiteral("size")).toVariant().toLongLong();
        const bool readOnly = jsonFlag(d.value(QStringLiteral("ro")));
        const bool removable = jsonFlag(d.value(QStringLiteral("rm"))) || jsonFlag(d.value(QStringLiteral("hotplug")));
        const bool mounted = hasMountedDescendant(d);
        const bool activeMappedStorage = hasActiveMappedDescendant(d);
        const bool partitionUsesP = QRegularExpression(
            QStringLiteral("^(?:nvme\\d+n\\d+|mmcblk\\d+|pmem\\d+)$"))
            .match(name).hasMatch();
        const QString partitionSuffix = partitionUsesP
            ? QStringLiteral("(?:p[0-9]+)?")
            : QStringLiteral("(?:[0-9]+)?");
        const QRegularExpression runningDevicePattern(
            QStringLiteral("(?:^|\\s)/dev/%1%2(?:\\s|$)")
                .arg(QRegularExpression::escape(name), partitionSuffix));
        const bool runningMedia = runningDevicePattern.match(runningSource).hasMatch()
                                  || hasProtectedMountedDescendant(d);
        const bool supportedPath = QRegularExpression(
            QStringLiteral("^/dev/(?:vd[a-z]+|sd[a-z]+|xvd[a-z]+|nvme\\d+n\\d+|mmcblk\\d+|pmem\\d+)$"))
            .match(devicePath).hasMatch();
        const qint64 minimumRootBytes = 8LL * 1024 * 1024 * 1024;
        const qint64 layoutOverheadBytes = 515LL * 1024 * 1024;
        const qint64 absoluteMinimumBytes = minimumRootBytes + layoutOverheadBytes;
        const qint64 recommendedDiskBytes = 16LL * 1024 * 1024 * 1024;
        const int logicalSectorSize = d.value(QStringLiteral("log-sec")).toVariant().toInt();
        const bool supportedSectorSize = logicalSectorSize == 512 || logicalSectorSize == 4096;
        const bool eligible = supportedPath && supportedSectorSize && !readOnly && !runningMedia
                              && size >= absoluteMinimumBytes;
        // Archinstall may need the whole selected disk to be quiescent even in
        // existing-partition mode. Active mappings are therefore released for
        // the confirmed disk immediately before the destructive handoff.
        const bool partitionInstallEligible = supportedPath && supportedSectorSize && !readOnly && !runningMedia;
        QString reason;
        if (runningMedia) reason = tr("This device contains the running installer or a protected Live-system mount.");
        else if (readOnly) reason = tr("This storage device is read-only.");
        else if (!supportedPath) reason = tr("This storage device type is not supported by the safe installer backend.");
        else if (!supportedSectorSize) reason = tr("This storage device uses an unsupported logical sector size.");
        else if (size < absoluteMinimumBytes) reason = tr("This device is too small for the minimum install layout.");
        QStringList warnings;
        if (removable) warnings.append(tr("This is removable or hot-plug storage. Keep it connected until installation finishes."));
        if (mounted || activeMappedStorage)
            warnings.append(tr("Active filesystems, swap, encryption, LVM, RAID, or device-mapper layers on this disk will be released after final confirmation. Other partitions are not formatted."));
        if (size > 0 && size < recommendedDiskBytes)
            warnings.append(tr("Less than 16 GiB is available. Installation is allowed, but free space may be tight."));
        QVariantList partitions;
        const qint64 recommendedRootBytes = 16LL * 1024 * 1024 * 1024;
        const qint64 minimumEfiBytes = 512LL * 1024 * 1024;
        const QString efiGuid = QStringLiteral("c12a7328-f81f-11d2-ba4b-00a0c93ec93b");
        for (const QJsonValue &childValue : d.value(QStringLiteral("children")).toArray()) {
            const QJsonObject child = childValue.toObject();
            if (child.value(QStringLiteral("type")).toString() != QStringLiteral("part"))
                continue;
            const qint64 partitionSize = child.value(QStringLiteral("size")).toVariant().toLongLong();
            const bool partitionMounted = hasMountedDescendant(child);
            const bool partitionMapped = hasActiveMappedDescendant(child);
            const QString parttype = child.value(QStringLiteral("parttype")).toString().toLower();
            const QString fstype = child.value(QStringLiteral("fstype")).toString().toLower();
            const bool isEfi = parttype == efiGuid;
            const bool eligibleRoot = partitionInstallEligible
                                      && !isEfi && partitionSize >= minimumRootBytes;
            const bool eligibleEfi = partitionInstallEligible && isEfi
                                     && partitionSize >= minimumEfiBytes
                                     && (fstype == QStringLiteral("vfat") || fstype == QStringLiteral("fat")
                                         || fstype == QStringLiteral("fat16") || fstype == QStringLiteral("fat32"));
            QString partitionReason;
            if (!partitionInstallEligible)
                partitionReason = reason;
            else if (isEfi && !eligibleEfi)
                partitionReason = tr("EFI partition is not a supported FAT ESP or is smaller than 512 MiB.");
            else if (!isEfi && partitionSize < minimumRootBytes)
                partitionReason = tr("This partition is too small for the minimum MeoArch root layout.");
            else if (isEfi)
                partitionReason = tr("EFI System Partition — preserved for boot files.");
            QStringList partitionWarnings;
            if (partitionMounted || partitionMapped)
                partitionWarnings.append(tr("This partition has active storage use that will be released after final confirmation."));
            if (eligibleRoot && partitionSize < recommendedRootBytes)
                partitionWarnings.append(tr("This root partition is smaller than the recommended 16 GiB."));
            if (removable)
                partitionWarnings.append(tr("This partition is on removable or hot-plug storage."));
            partitions.append(row({
                {"name", child.value(QStringLiteral("name")).toString()},
                {"path", child.value(QStringLiteral("path")).toString()},
                {"sizeBytes", partitionSize}, {"size", QLocale().formattedDataSize(partitionSize)},
                {"startSectors", child.value(QStringLiteral("start")).toVariant().toLongLong()},
                {"sizeSectors", logicalSectorSize > 0 ? partitionSize / logicalSectorSize : 0},
                {"logicalSectorSize", logicalSectorSize}, {"partn", child.value(QStringLiteral("partn")).toVariant().toInt()},
                {"fstype", fstype}, {"fslabel", child.value(QStringLiteral("label")).toString().trimmed()},
                {"parttype", parttype}, {"mounted", partitionMounted},
                {"isEfi", isEfi}, {"eligibleRoot", eligibleRoot}, {"eligibleEfi", eligibleEfi},
                {"unavailableReason", partitionReason}, {"warning", partitionWarnings.join(QLatin1Char(' '))},
            }));
        }
        QString partitionReason = partitionInstallEligible ? QString() : reason;
        m_disks.append(row({{"id", stableId}, {"devicePath", devicePath}, {"name", d.value(QStringLiteral("model")).toString().trimmed().isEmpty() ? tr("Storage device") : d.value(QStringLiteral("model")).toString().trimmed()},
                            {"sizeBytes", size},
                            {"size", QLocale().formattedDataSize(size)}, {"available", tr("Capacity ") + QLocale().formattedDataSize(size)},
                            {"kind", removable ? tr("Removable") : (jsonFlag(d.value(QStringLiteral("rota"))) ? tr("HDD") : tr("SSD"))},
                            {"serial", d.value(QStringLiteral("serial")).toString()}, {"wwn", d.value(QStringLiteral("wwn")).toString()},
                            {"logicalSectorSize", logicalSectorSize},
                            {"transport", d.value(QStringLiteral("tran")).toString()}, {"eligible", eligible}, {"unavailableReason", reason},
                            {"warning", warnings.join(QLatin1Char(' '))},
                            {"partitions", partitions}, {"partitionInstallEligible", partitionInstallEligible},
                            {"partitionUnavailableReason", partitionReason}}));
    }
    if (m_disks.isEmpty())
        setError(tr("No storage device was detected. Preview disks are never shown in production mode."));
    emit disksChanged();
}

bool InstallerController::validateAccount(const QString &username, const QString &hostname,
                                          const QString &password, const QString &confirmation)
{
    if (!QRegularExpression(QStringLiteral("^[a-z_][a-z0-9_-]{0,31}$")).match(username).hasMatch()) {
        setError(tr("Username must use lowercase letters, numbers, _ or -.")); return false;
    }
    if (!QRegularExpression(QStringLiteral("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$" )).match(hostname).hasMatch()) {
        setError(tr("Computer name must be 1–63 lowercase letters, numbers or hyphens.")); return false;
    }
    if (password.size() < 8) { setError(tr("Password must contain at least 8 characters.")); return false; }
    if (password != confirmation) { setError(tr("Passwords do not match.")); return false; }
    setError({});
    return true;
}

void InstallerController::saveAccount(const QString &fullName, const QString &username, const QString &hostname,
                                      const QString &password, const QString &confirmation,
                                      bool separateRootPassword, const QString &rootPassword,
                                      const QString &rootConfirmation)
{
    if (m_installationState == QStringLiteral("running")) {
        setError(tr("Account details cannot change while installation is running."));
        emit accountFailed();
        return;
    }
    discardAccountPasswordHash();
    if (!validateAccount(username, hostname, password, confirmation)) {
        emit accountFailed();
        return;
    }
    if (fullName.trimmed().isEmpty()) {
        setError(tr("Enter your full name."));
        emit accountFailed();
        return;
    }
    if (separateRootPassword && (rootPassword.size() < 8 || rootPassword != rootConfirmation)) {
        setError(tr("Enter and confirm a separate root password with at least 8 characters."));
        emit accountFailed();
        return;
    }
    writeSelection(QStringLiteral("user"), QStringLiteral("fullName"), fullName.trimmed());
    writeSelection(QStringLiteral("user"), QStringLiteral("username"), username);
    writeSelection(QStringLiteral("user"), QStringLiteral("hostname"), hostname);
    const quint64 revision = m_accountHashRevision;
    hashAccountPassword(password, revision,
                        [this, revision, separateRootPassword, rootPassword](const QString &hash) {
        m_userPasswordHash = hash;
        if (!separateRootPassword) {
            m_rootPasswordHash = hash;
            setError({});
            emit accountReady();
            return;
        }
        hashAccountPassword(rootPassword, revision, [this](const QString &rootHash) {
            m_rootPasswordHash = rootHash;
            setError({});
            emit accountReady();
        });
    });
}

void InstallerController::hashAccountPassword(const QString &password, quint64 revision,
                                               std::function<void(const QString &)> onReady)
{
    auto *process = new QProcess(this);
    m_accountHashProcess = process;
    connect(process, &QProcess::started, this, [process, password] {
        process->write(password.toUtf8());
        process->write("\n");
        process->closeWriteChannel();
    });
    connect(process, &QProcess::errorOccurred, this, [this, process, revision](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || revision != m_accountHashRevision || process != m_accountHashProcess)
            return;
        m_accountHashProcess = nullptr;
        process->deleteLater();
        discardAccountPasswordHash();
        setError(tr("Could not start the account password helper."));
        emit accountFailed();
    });
    connect(process, &QProcess::finished, this, [this, process, revision, onReady](int exitCode, QProcess::ExitStatus status) {
        if (revision != m_accountHashRevision || process != m_accountHashProcess) {
            process->deleteLater();
            return;
        }
        m_accountHashProcess = nullptr;
        if (status != QProcess::NormalExit || exitCode != 0) {
            discardAccountPasswordHash();
            if (exitCode == 124 || exitCode == 137)
                setError(tr("Password hashing timed out. Retry saving the account."));
            else
                setError(tr("Could not securely hash the account password."));
            process->deleteLater();
            emit accountFailed();
            return;
        }
        const QString hash = QString::fromUtf8(process->readAllStandardOutput()).trimmed();
        process->deleteLater();
        if (!hash.startsWith(QStringLiteral("$6$"))) {
            discardAccountPasswordHash();
            setError(tr("The password hashing helper returned an invalid result."));
            emit accountFailed();
            return;
        }
        onReady(hash);
    });
    process->start(QStringLiteral("/usr/bin/timeout"),
                   {QStringLiteral("--signal=TERM"), QStringLiteral("--kill-after=2s"), QStringLiteral("10s"),
                    QStringLiteral("openssl"), QStringLiteral("passwd"), QStringLiteral("-6"), QStringLiteral("-stdin")});
}

QString InstallerController::sourceRoot() const
{
    const QString env = qEnvironmentVariable("MEOARCH_INSTALLER_ROOT");
    if (!env.isEmpty()) return env;
    return QStringLiteral("/opt/meoarch-installer");
}

void InstallerController::persistSelections()
{
    const QString directory = installerStateDirectory();
    QDir().mkpath(directory);
    const QString path = QDir(directory).absoluteFilePath(QStringLiteral("selections.json"));
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) { setError(file.errorString()); return; }
    file.write(QJsonDocument(QJsonObject::fromVariantMap(m_selections)).toJson(QJsonDocument::Indented));
    if (!file.commit()) setError(file.errorString());
}

void InstallerController::setPreflight(const QString &state, const QString &message)
{
    m_preflightState = state;
    m_preflightMessage = message;
    emit preflightChanged();
}

bool InstallerController::loadGeneratedInstallPlan(const QString &directory)
{
    QFile file(QDir(directory).absoluteFilePath(QStringLiteral("generated/install-plan.json")));
    if (!file.open(QIODevice::ReadOnly)) {
        setError(tr("The generated Meo package plan is missing."));
        return false;
    }
    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
        setError(tr("The generated Meo package plan is invalid."));
        return false;
    }
    const QVariantMap plan = document.object().toVariantMap();
    const QVariantMap repository = plan.value(QStringLiteral("repository")).toMap();
    const QVariantMap package = plan.value(QStringLiteral("package")).toMap();
    const QVariantMap applications = plan.value(QStringLiteral("applications")).toMap();
    if (plan.value(QStringLiteral("schemaVersion")).toInt() != 2
        || repository.value(QStringLiteral("repositories")).toList().isEmpty()
        || package.value(QStringLiteral("packages")).toList().isEmpty()
        || applications.value(QStringLiteral("source")).toString() != QStringLiteral("arch-official")) {
        setError(tr("The generated Meo package plan is incomplete."));
        return false;
    }
    m_installPlan = plan;
    emit preflightChanged();
    return true;
}

void InstallerController::prepareInstallation()
{
    if (m_installationState == QStringLiteral("running"))
        return;
    if (m_accountHashProcess) {
        setError(tr("The account password is still being prepared. Please wait a moment."));
        return;
    }
    if (m_preparationRunning) {
        setError(tr("The previous preparation is still finishing. Please retry shortly."));
        return;
    }
    ++m_planRevision;
    discardGeneratedPlan();
    setError({});
    m_installPlan.clear();
    m_summaryConfirmed = false;
    m_confirmedPlanRevision = 0;
    // Network-profile transfer is optional. Stage or safely drop that choice
    // before entering the checking state so an automatic fallback cannot
    // invalidate the preflight that is about to start.
    if (!stageNetworkHandoff()) {
        setPreflight(QStringLiteral("failed"), m_errorMessage);
        return;
    }
    setPreflight(QStringLiteral("checking"), tr("Generating and validating the installation plan…"));
    persistSelections();
    if (!m_errorMessage.isEmpty()) {
        setPreflight(QStringLiteral("failed"), m_errorMessage);
        return;
    }
    const QString directory = installerStateDirectory();
    const QString path = QDir(directory).absoluteFilePath(QStringLiteral("selections.json"));
#ifdef Q_OS_LINUX
    const QString generator = QDir(sourceRoot()).absoluteFilePath(QStringLiteral("backend/generate-config.py"));
    if (QFileInfo::exists(generator)) {
        if (m_userPasswordHash.isEmpty() || m_rootPasswordHash.isEmpty()) {
            setError(tr("Set a valid account password before generating the installation plan."));
            setPreflight(QStringLiteral("failed"), m_errorMessage);
            return;
        }
        const QString credentialsPath = QDir(directory).absoluteFilePath(QStringLiteral("credential-input.json"));
        QSaveFile credentials(credentialsPath);
        credentials.setDirectWriteFallback(false);
        if (!credentials.open(QIODevice::WriteOnly)) {
            setError(credentials.errorString());
            setPreflight(QStringLiteral("failed"), m_errorMessage);
            return;
        }
        credentials.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        credentials.write(QJsonDocument(QJsonObject{
            {QStringLiteral("userPasswordHash"), m_userPasswordHash},
            {QStringLiteral("rootPasswordHash"), m_rootPasswordHash}
        }).toJson(QJsonDocument::Compact));
        if (!credentials.commit()) {
            setError(credentials.errorString());
            setPreflight(QStringLiteral("failed"), m_errorMessage);
            return;
        }
        auto *process = new QProcess(this);
        m_preparationRunning = true;
        const quint64 revision = m_planRevision;
        connect(process, &QProcess::errorOccurred, this, [this, process, credentialsPath, revision](QProcess::ProcessError error) {
            if (error != QProcess::FailedToStart)
                return;
            m_preparationRunning = false;
            QFile::remove(credentialsPath);
            process->deleteLater();
            discardGeneratedPlan();
            if (revision == m_planRevision)
                setPreflight(QStringLiteral("failed"), tr("Could not start the configuration generator."));
        });
        connect(process, &QProcess::finished, this, [this, process, credentialsPath, directory, revision](int exitCode, QProcess::ExitStatus status) {
            m_preparationRunning = false;
            QFile::remove(credentialsPath);
            const QString details = QString::fromUtf8(process->readAllStandardError()).trimmed();
            process->deleteLater();
            if (revision != m_planRevision) {
                discardGeneratedPlan();
                return;
            }
            if (status != QProcess::NormalExit || exitCode != 0) {
                if (exitCode == 124 || exitCode == 137)
                    setError(tr("Generating the installation plan timed out. Retry after checking the Live system and storage."));
                else
                    setError(details.isEmpty() ? tr("Could not generate the Archinstall installation plan.") : details);
                setPreflight(QStringLiteral("failed"), m_errorMessage);
                return;
            }
            if (!loadGeneratedInstallPlan(directory)) {
                setPreflight(QStringLiteral("failed"), m_errorMessage);
                return;
            }
            startArchinstallPreflight();
        });
        process->start(QStringLiteral("/usr/bin/timeout"),
                       {QStringLiteral("--signal=TERM"), QStringLiteral("--kill-after=5s"), QStringLiteral("45s"),
                        QStringLiteral("python3"), generator, QStringLiteral("--data-dir"),
                        QDir(sourceRoot()).absoluteFilePath(QStringLiteral("data")),
                        QStringLiteral("--state-dir"), directory, QStringLiteral("--selections"), path,
                        QStringLiteral("--credentials"), credentialsPath});
        return;
    }
#endif
    setPreflight(QStringLiteral("failed"), tr("The Linux installation backend is unavailable."));
}

void InstallerController::startArchinstallPreflight()
{
    const QString directory = installerStateDirectory();
    const QString script = QDir(sourceRoot()).absoluteFilePath(QStringLiteral("backend/archinstall-preflight.sh"));
    if (!QFileInfo::exists(script)) {
        setPreflight(QStringLiteral("failed"), tr("The Archinstall preflight helper is missing."));
        return;
    }
    setPreflight(QStringLiteral("checking"), tr("Checking the generated Archinstall configuration…"));
    auto *process = new QProcess(this);
    m_preparationRunning = true;
    const quint64 revision = m_planRevision;
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("MEOARCH_INSTALLER_STATE_DIR"), directory);
    process->setProcessEnvironment(environment);
    connect(process, &QProcess::errorOccurred, this, [this, process, revision](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        m_preparationRunning = false;
        process->deleteLater();
        discardGeneratedPlan();
        if (revision == m_planRevision)
            setPreflight(QStringLiteral("failed"), tr("Could not start the Archinstall preflight."));
    });
    connect(process, &QProcess::finished, this, [this, process, directory, revision](int exitCode, QProcess::ExitStatus status) {
        m_preparationRunning = false;
        process->deleteLater();
        if (revision != m_planRevision) {
            discardGeneratedPlan();
            return;
        }
        const QFile statusFile(QDir(directory).absoluteFilePath(QStringLiteral("preflight_status.json")));
        QString message = tr("The generated Archinstall configuration was rejected.");
        QString state = QStringLiteral("failed");
        if (exitCode == 124 || exitCode == 137) {
            message = tr("Installation preflight timed out. Check the connection and retry.");
        } else if (status == QProcess::NormalExit && exitCode == 0 && statusFile.exists()) {
            QFile file(statusFile.fileName());
            if (file.open(QIODevice::ReadOnly)) {
                const QJsonObject result = QJsonDocument::fromJson(file.readAll()).object();
                message = result.value(QStringLiteral("message")).toString(message);
                if (result.value(QStringLiteral("state")).toString() == QStringLiteral("complete"))
                    state = QStringLiteral("ready");
            }
        }
        setPreflight(state, message);
    });
    process->start(QStringLiteral("/usr/bin/timeout"),
                   {QStringLiteral("--signal=TERM"), QStringLiteral("--kill-after=10s"),
                    QStringLiteral("330s"), script});
}

void InstallerController::confirmSummary()
{
    if (!readyToInstall()) {
        setError(tr("The installation plan is not ready. Resolve the preflight result first."));
        return;
    }
    m_summaryConfirmed = false;
    m_confirmedPlanRevision = 0;
    const QString directory = installerStateDirectory();
    if (!QDir().mkpath(directory)) {
        setError(tr("Could not create the installation state directory."));
        return;
    }
    QSaveFile marker(QDir(directory).absoluteFilePath(QStringLiteral("summary_confirmed")));
    marker.setDirectWriteFallback(false);
    if (!marker.open(QIODevice::WriteOnly)
        || !marker.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner)
        || marker.write("confirmed\n") < 0
        || !marker.commit()) {
        setError(tr("Could not record the summary confirmation."));
        return;
    }
    m_summaryConfirmed = true;
    m_confirmedPlanRevision = m_planRevision;
}

void InstallerController::startInstallation()
{
    if (m_installationState == QStringLiteral("running") || m_installationProcess) {
        setError(tr("Installation is already running."));
        return;
    }
    if (m_installationState == QStringLiteral("complete")) {
        setError(tr("Installation has already completed. Restart into the installed system instead."));
        return;
    }
    if (!m_summaryConfirmed || m_confirmedPlanRevision != m_planRevision || !readyToInstall()) {
        setError(tr("Review and confirm a ready installation plan before installing."));
        return;
    }
    m_installationProgress = 0;
    m_installationFailureDetails.clear();
    m_installationRetryable = false;
    updateInstallation(QStringLiteral("running"), 0, QStringLiteral("preflight"), tr("Preparing installation."));
    if (!m_realInstallEnabled) {
        m_summaryConfirmed = false;
        m_confirmedPlanRevision = 0;
        updateInstallation(QStringLiteral("failed"), 0, QStringLiteral("blocked"), tr("Real installation is disabled outside production mode."));
        setPreflight(QStringLiteral("failed"), tr("Real installation is disabled. Generate a new plan only from an authorized production session."));
        setError(m_installationMessage);
        return;
    }
    const QString script = QDir(sourceRoot()).absoluteFilePath(QStringLiteral("backend/run-archinstall.sh"));
    if (!QFileInfo::exists(script)) {
        m_summaryConfirmed = false;
        m_confirmedPlanRevision = 0;
        setError(tr("The Archinstall adapter is missing."));
        updateInstallation(QStringLiteral("failed"), 0, QStringLiteral("blocked"), m_errorMessage);
        setPreflight(QStringLiteral("failed"), tr("The installation backend is missing. Return to a complete Live image before trying again."));
        return;
    }
    const QString stateDirectory = installerStateDirectory();
    auto *process = new QProcess(this);
    m_installationProcess = process;
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("MEOARCH_INSTALLER_STATE_DIR"), stateDirectory);
    process->setProcessEnvironment(environment);
    process->setProcessChannelMode(QProcess::MergedChannels);
    const QString eventsPath = QDir(stateDirectory).absoluteFilePath(QStringLiteral("logs/install-events.jsonl"));
    const qint64 eventsStartOffset = QFileInfo(eventsPath).exists() ? QFileInfo(eventsPath).size() : 0;
    if (m_progressTimer) {
        m_progressTimer->stop();
        m_progressTimer->deleteLater();
    }
    m_progressTimer = new QTimer(this);
    m_progressTimer->setInterval(350);
    connect(m_progressTimer, &QTimer::timeout, this, [this, eventsPath, eventsStartOffset] {
        QFile events(eventsPath);
        if (!events.open(QIODevice::ReadOnly | QIODevice::Text))
            return;
        qint64 startOffset = eventsStartOffset;
        if (startOffset < 0 || startOffset > events.size())
            startOffset = 0;
        if (!events.seek(startOffset))
            return;
        QByteArray lastLine;
        while (!events.atEnd()) {
            const QByteArray line = events.readLine().trimmed();
            if (!line.isEmpty())
                lastLine = line;
        }
        const QJsonObject event = QJsonDocument::fromJson(lastLine).object();
        if (event.value(QStringLiteral("event")).toString() != QStringLiteral("stage"))
            return;
        const QJsonValue progressValue = event.value(QStringLiteral("progress"));
        if (!progressValue.isDouble())
            return;
        const int progress = progressValue.toInt();
        updateInstallation(QStringLiteral("running"), progress,
                           event.value(QStringLiteral("id")).toString(),
                           event.value(QStringLiteral("message")).toString());
    });
    m_progressTimer->start();
    const auto stopProgress = [this] {
        if (m_progressTimer) {
            m_progressTimer->stop();
            m_progressTimer->deleteLater();
            m_progressTimer = nullptr;
        }
    };
    connect(process, &QProcess::errorOccurred, this, [this, process, stopProgress](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart || process != m_installationProcess)
            return;
        stopProgress();
        m_installationProcess = nullptr;
        m_summaryConfirmed = false;
        m_confirmedPlanRevision = 0;
        m_installationFailureDetails = tr("The installation backend could not be started. Check the saved log and the Live image contents before retrying.");
        updateInstallation(QStringLiteral("failed"), m_installationProgress, m_installationStage, tr("Installation stopped."));
        setPreflight(QStringLiteral("failed"), tr("Installation did not start. Generate and validate a new plan before trying again."));
        setError(m_installationFailureDetails);
        process->deleteLater();
        emit installationChanged();
    });
    connect(process, &QProcess::finished, this, [this, process, eventsPath, eventsStartOffset, stopProgress](int exitCode, QProcess::ExitStatus status) {
        if (process != m_installationProcess) {
            process->deleteLater();
            return;
        }
        stopProgress();
        m_installationProcess = nullptr;
        if (status == QProcess::NormalExit && exitCode == 0 && hasVerifiedCompletionEvent(eventsPath, eventsStartOffset))
            updateInstallation(QStringLiteral("complete"), 100, QStringLiteral("complete"), tr("Installation complete."));
        else {
            m_installationFailureDetails = conciseProcessFailure(QString::fromUtf8(process->readAllStandardOutput()));
            if (status == QProcess::NormalExit && exitCode == 0 && m_installationFailureDetails.isEmpty())
                m_installationFailureDetails = tr("The installation backend exited without the verified completion event. The target is not marked complete.");
            if (m_installationFailureDetails.isEmpty())
                m_installationFailureDetails = tr("The installer process ended without a diagnostic line. Open the saved log before retrying.");
            // A failure before any disk-writing command (network, mirror or
            // repository checks) keeps the confirmed plan so the user can fix
            // the connection and retry in place. The backend re-verifies the
            // plan, preflight digest and disk identity on every run.
            m_installationRetryable = status == QProcess::NormalExit
                                      && failedBeforeDiskWork(eventsPath, eventsStartOffset);
            if (!m_installationRetryable) {
                m_summaryConfirmed = false;
                m_confirmedPlanRevision = 0;
            }
            updateInstallation(QStringLiteral("failed"), m_installationProgress, m_installationStage, tr("Installation stopped."));
            setError(m_installationFailureDetails);
            if (!m_installationRetryable)
                setPreflight(QStringLiteral("failed"), tr("Installation did not complete. Generate and validate a new plan before trying again."));
        }
        process->deleteLater();
        emit installationChanged();
    });
    process->start(script);
}

void InstallerController::retryInstallation()
{
    if (m_installationState != QStringLiteral("failed") || !m_installationRetryable || m_installationProcess) {
        setError(tr("This installation attempt cannot be retried in place. Restart the Live session first."));
        return;
    }
    // Re-record the confirmation for the same reviewed plan revision; the
    // backend consumes the marker only once disk work begins.
    const quint64 revision = m_confirmedPlanRevision;
    confirmSummary();
    if (!m_summaryConfirmed || revision != m_planRevision) {
        m_installationRetryable = false;
        emit installationChanged();
        return;
    }
    setError({});
    startInstallation();
}

void InstallerController::updateInstallation(const QString &state, int progress, const QString &stage, const QString &message)
{
    m_installationState = state;
    m_installationProgress = std::clamp(progress, m_installationProgress, 100);
    m_installationStage = stage;
    m_installationMessage = message;
    emit installationChanged();
}

void InstallerController::requestRestart()
{
    if (!m_systemActionsEnabled) {
        setError(tr("Restart is disabled in preview mode."));
        return;
    }
    if (m_installationState != QStringLiteral("complete") && m_installationState != QStringLiteral("failed")) {
        setError(tr("Restart is available only after target validation completes or installation fails."));
        return;
    }
    if (!QProcess::startDetached(QStringLiteral("systemctl"), {QStringLiteral("reboot")}))
        setError(tr("Could not request a restart from the Live system."));
}
void InstallerController::requestShutdown()
{
    if (!m_systemActionsEnabled) {
        setError(tr("Shut down is disabled in preview mode."));
        return;
    }
    if (m_installationState != QStringLiteral("complete")) {
        setError(tr("Shut down is available only after target validation completes."));
        return;
    }
    if (!QProcess::startDetached(QStringLiteral("systemctl"), {QStringLiteral("poweroff")}))
        setError(tr("Could not request shutdown from the Live system."));
}
void InstallerController::setError(const QString &message) { m_errorMessage = message; emit errorMessageChanged(); }

QString InstallerController::installationLogPath() const
{
    return QDir(installerStateDirectory()).absoluteFilePath(QStringLiteral("logs/install.log"));
}

QString InstallerController::installationLogDetails() const
{
    QFile log(installationLogPath());
    if (!log.open(QIODevice::ReadOnly | QIODevice::Text))
        return tr("The diagnostic log is not available yet.");
    constexpr qint64 limit = 64 * 1024;
    if (log.size() > limit)
        log.seek(log.size() - limit);
    return QString::fromUtf8(log.read(limit));
}

// ---- AI proposal (installer MCP) -------------------------------------------

namespace {
QString aiProposalPath()
{
    // The proposal lives in the Live user's runtime directory, next to the
    // Wayland socket the installer already trusts for Live-user launches.
    const QString endpoint = qEnvironmentVariable("WAYLAND_DISPLAY");
    if (!QRegularExpression(QStringLiteral("^/run/user/[0-9]+/wayland-[0-9]{1,4}$")).match(endpoint).hasMatch())
        return {};
    return QFileInfo(endpoint).absolutePath() + QStringLiteral("/meo-installer/ai-proposal.json");
}

bool fullMatch(const QString &pattern, const QString &value)
{
    return QRegularExpression(QStringLiteral("^(?:%1)$").arg(pattern)).match(value).hasMatch();
}
}

void InstallerController::refreshAiProposal()
{
    auto clear = [this] {
        if (!m_aiProposal.isEmpty()) {
            m_aiProposal.clear();
            emit aiProposalChanged();
        }
    };
    const QString path = aiProposalPath();
    if (path.isEmpty() || m_installationState == QStringLiteral("running"))
        return clear();

    const QFileInfo info(path);
    uint liveUid = static_cast<uint>(-1);
#ifdef Q_OS_UNIX
    if (const passwd *entry = getpwnam("live"))
        liveUid = entry->pw_uid;
#endif
    // A root process must not trust a file another user could have swapped in.
    if (!info.exists() || info.isSymLink() || !info.isFile() || info.size() > 16 * 1024
        || info.ownerId() != liveUid)
        return clear();

    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return clear();
    const QJsonObject root = QJsonDocument::fromJson(file.readAll()).object();
    if (root.value(QStringLiteral("schemaVersion")).toInt() != 1)
        return clear();

    QSet<QString> knownApps;
    for (const QVariant &entry : std::as_const(m_softwareCatalog))
        knownApps.insert(entry.toMap().value(QStringLiteral("id")).toString());

    QVariantMap accepted;   // section -> map
    QVariantList rows;      // [{label, value}] for display
    const QJsonObject selections = root.value(QStringLiteral("selections")).toObject();
    auto add = [&](const QString &sectionName, const QString &key, const QVariant &value, const QString &label,
                   const QString &shown) {
        QVariantMap data = accepted.value(sectionName).toMap();
        data.insert(key, value);
        accepted.insert(sectionName, data);
        rows.append(QVariantMap{{QStringLiteral("label"), label}, {QStringLiteral("value"), shown}});
    };

    const QJsonObject locale = selections.value(QStringLiteral("locale")).toObject();
    if (fullMatch(QStringLiteral("[a-z]{2,3}_[A-Z]{2}\\.UTF-8"), locale.value(QStringLiteral("systemLocale")).toString()))
        add(QStringLiteral("locale"), QStringLiteral("systemLocale"), locale.value(QStringLiteral("systemLocale")).toString(),
            tr("System language"), locale.value(QStringLiteral("systemLocale")).toString());
    if (fullMatch(QStringLiteral("[A-Za-z0-9_+\\-]+(?:/[A-Za-z0-9_+\\-]+){0,2}"), locale.value(QStringLiteral("timezone")).toString()))
        add(QStringLiteral("locale"), QStringLiteral("timezone"), locale.value(QStringLiteral("timezone")).toString(),
            tr("Time zone"), locale.value(QStringLiteral("timezone")).toString());
    if (fullMatch(QStringLiteral("[a-z0-9_\\-]{1,32}"), locale.value(QStringLiteral("keyboardLayout")).toString()))
        add(QStringLiteral("locale"), QStringLiteral("keyboardLayout"), locale.value(QStringLiteral("keyboardLayout")).toString(),
            tr("Keyboard layout"), locale.value(QStringLiteral("keyboardLayout")).toString());

    const QJsonObject software = selections.value(QStringLiteral("software")).toObject();
    const QString profile = software.value(QStringLiteral("profile")).toString();
    if (profile == QStringLiteral("recommended") || profile == QStringLiteral("minimal"))
        add(QStringLiteral("software"), QStringLiteral("profile"), profile, tr("Software profile"), profile);
    const QString channel = software.value(QStringLiteral("channel")).toString();
    if (channel == QStringLiteral("stable") || channel == QStringLiteral("beta"))
        add(QStringLiteral("software"), QStringLiteral("channel"), channel, tr("Update channel"), channel);
    QVariantList apps;
    for (const QJsonValue &value : software.value(QStringLiteral("applications")).toArray()) {
        if (knownApps.contains(value.toString()))
            apps.append(value.toString());
    }
    if (!apps.isEmpty()) {
        QStringList names;
        for (const QVariant &id : std::as_const(apps))
            names << id.toString();
        add(QStringLiteral("software"), QStringLiteral("applications"), apps, tr("Applications"), names.join(QStringLiteral(", ")));
    }

    const QJsonObject disk = selections.value(QStringLiteral("disk")).toObject();
    const QString filesystem = disk.value(QStringLiteral("filesystem")).toString();
    if (filesystem == QStringLiteral("btrfs") || filesystem == QStringLiteral("ext4"))
        add(QStringLiteral("disk"), QStringLiteral("filesystem"), filesystem, tr("Filesystem"), filesystem);
    // Preselection only: must match a real, eligible disk. The erase is still
    // confirmed by the person on the final screen.
    const QString targetDisk = disk.value(QStringLiteral("target")).toString();
    if (!targetDisk.isEmpty()) {
        for (const QVariant &entry : std::as_const(m_disks)) {
            const QVariantMap known = entry.toMap();
            if (known.value(QStringLiteral("id")).toString() == targetDisk
                && known.value(QStringLiteral("eligible")).toBool()) {
                const QString label = known.value(QStringLiteral("model")).toString();
                add(QStringLiteral("disk"), QStringLiteral("target"), targetDisk, tr("Target disk"),
                    label.isEmpty() ? targetDisk : label + QStringLiteral(" (") + targetDisk + QLatin1Char(')'));
                break;
            }
        }
    }
    const QString swap = disk.value(QStringLiteral("swap")).toString();
    if (swap == QStringLiteral("zram") || swap == QStringLiteral("file") || swap == QStringLiteral("none"))
        add(QStringLiteral("disk"), QStringLiteral("swap"), swap, tr("Swap"), swap);
    if (disk.value(QStringLiteral("separateHome")).isBool())
        add(QStringLiteral("disk"), QStringLiteral("separateHome"), disk.value(QStringLiteral("separateHome")).toBool(),
            tr("Separate home"), disk.value(QStringLiteral("separateHome")).toBool() ? tr("Yes") : tr("No"));
    const QJsonObject privacy = selections.value(QStringLiteral("privacy")).toObject();
    if (privacy.value(QStringLiteral("firewall")).isBool())
        add(QStringLiteral("privacy"), QStringLiteral("firewall"), privacy.value(QStringLiteral("firewall")).toBool(),
            tr("Firewall"), privacy.value(QStringLiteral("firewall")).toBool() ? tr("On") : tr("Off"));

    if (rows.isEmpty())
        return clear();
    m_aiProposal = QVariantMap{
        {QStringLiteral("rationale"), root.value(QStringLiteral("rationale")).toString().left(500)},
        {QStringLiteral("changes"), rows},
        {QStringLiteral("selections"), accepted},
    };
    emit aiProposalChanged();
}

void InstallerController::applyAiProposal()
{
    if (m_aiProposal.isEmpty() || m_installationState == QStringLiteral("running"))
        return;
    const QVariantMap accepted = m_aiProposal.value(QStringLiteral("selections")).toMap();
    const QVariantMap locale = accepted.value(QStringLiteral("locale")).toMap();
    // Use the public setters so derived values (language, encoding) stay consistent.
    if (locale.contains(QStringLiteral("systemLocale")))
        setSystemLocale(locale.value(QStringLiteral("systemLocale")).toString());
    if (locale.contains(QStringLiteral("timezone")))
        setTimeZone(locale.value(QStringLiteral("timezone")).toString());
    if (locale.contains(QStringLiteral("keyboardLayout")))
        setKeyboardLayout(locale.value(QStringLiteral("keyboardLayout")).toString());
    for (auto sectionIt = accepted.cbegin(); sectionIt != accepted.cend(); ++sectionIt) {
        if (sectionIt.key() == QStringLiteral("locale"))
            continue;
        const QVariantMap values = sectionIt.value().toMap();
        for (auto it = values.cbegin(); it != values.cend(); ++it) {
            if (sectionIt.key() == QStringLiteral("disk") && it.key() == QStringLiteral("target"))
                setSelectedDisk(it.value().toString());   // re-checks eligibility
            else
                writeSelection(sectionIt.key(), it.key(), it.value());
        }
    }
    dismissAiProposal();
}

void InstallerController::dismissAiProposal()
{
    const QString path = aiProposalPath();
    if (!path.isEmpty())
        QFile::remove(path);
    if (!m_aiProposal.isEmpty()) {
        m_aiProposal.clear();
        emit aiProposalChanged();
    }
}

bool InstallerController::liveAssistAvailable() const
{
    const QString endpoint = qEnvironmentVariable("WAYLAND_DISPLAY");
    return m_systemActionsEnabled && QDir(QStringLiteral("/run/archiso")).exists()
        && QRegularExpression(QStringLiteral("^/run/user/[0-9]+/wayland-[0-9]{1,4}$")).match(endpoint).hasMatch();
}

// Starts one fixed application as the unprivileged Live user on the Live
// compositor. Callers pass only compile-time program/arguments; never a
// caller-supplied command line.
bool InstallerController::startLiveUserApp(const QString &program, const QStringList &arguments)
{
    if (!liveAssistAvailable())
        return false;
    const QString endpoint = qEnvironmentVariable("WAYLAND_DISPLAY");
    const QString runtime = QFileInfo(endpoint).absolutePath();
    QStringList command{QStringLiteral("-u"), QStringLiteral("live"), QStringLiteral("--"),
         QStringLiteral("/usr/bin/env"), QStringLiteral("-i"),
         QStringLiteral("HOME=/home/live"), QStringLiteral("USER=live"), QStringLiteral("LOGNAME=live"),
         QStringLiteral("PATH=/usr/bin:/usr/local/bin"), QStringLiteral("LANG=C.UTF-8"),
         QStringLiteral("XDG_RUNTIME_DIR=") + runtime,
         QStringLiteral("DBUS_SESSION_BUS_ADDRESS=unix:path=") + runtime + QStringLiteral("/bus"),
         QStringLiteral("WAYLAND_DISPLAY=") + QFileInfo(endpoint).fileName(),
         QStringLiteral("XDG_SESSION_TYPE=wayland"), QStringLiteral("XDG_CURRENT_DESKTOP=KDE"),
         program};
    command.append(arguments);
    return QProcess::startDetached(QStringLiteral("/usr/bin/runuser"), command);
}

void InstallerController::openLiveAi()
{
    // Chat can propose a plan, but only this Installer and Quick Repair own
    // writes and confirmations, so the AI gets no installer capability here.
    if (m_installationState == QStringLiteral("running")) {
        setError(tr("Meo AI is available again when installation stops."));
        return;
    }
    if (!QFileInfo::exists(QStringLiteral("/usr/bin/meo-ai"))) {
        setError(tr("Meo AI is not installed on this Live medium."));
        return;
    }
    if (!startLiveUserApp(QStringLiteral("/usr/bin/meo-ai"), {QStringLiteral("--live-recovery")}))
        setError(tr("Could not open Meo AI. Return to the Live desktop to launch it."));
}

void InstallerController::openLiveQuickRepair()
{
    if (m_installationState == QStringLiteral("running")) {
        setError(tr("Quick Repair is available again when installation stops."));
        return;
    }
    if (!startLiveUserApp(QStringLiteral("/usr/bin/meoarch-repair"), {QStringLiteral("--live")}))
        setError(tr("Could not open Quick Repair. Return to the Live desktop to launch it."));
}

void InstallerController::openLiveRepair()
{
    // Fixed application and identity; never a privileged desktop shell or
    // arbitrary caller-supplied command. Only the authorized desktop launch
    // supplies this bounded endpoint.
    const QString endpoint = qEnvironmentVariable("WAYLAND_DISPLAY");
    if (!m_systemActionsEnabled || m_installationState != QStringLiteral("failed")
        || !QDir(QStringLiteral("/run/archiso")).exists()
        || !QRegularExpression(QStringLiteral("^/run/user/[0-9]+/wayland-[0-9]{1,4}$")).match(endpoint).hasMatch()) {
        setError(tr("Quick Repair is available from the Live desktop after installation stops."));
        return;
    }
    const QString runtime = QFileInfo(endpoint).absolutePath();
    if (!QProcess::startDetached(QStringLiteral("/usr/bin/runuser"),
        {QStringLiteral("-u"), QStringLiteral("live"), QStringLiteral("--"),
         QStringLiteral("/usr/bin/env"), QStringLiteral("-i"),
         QStringLiteral("HOME=/home/live"), QStringLiteral("USER=live"), QStringLiteral("LOGNAME=live"),
         QStringLiteral("PATH=/usr/bin:/usr/local/bin"), QStringLiteral("LANG=C.UTF-8"),
         QStringLiteral("XDG_RUNTIME_DIR=") + runtime,
         QStringLiteral("DBUS_SESSION_BUS_ADDRESS=unix:path=") + runtime + QStringLiteral("/bus"),
         QStringLiteral("WAYLAND_DISPLAY=") + QFileInfo(endpoint).fileName(),
         QStringLiteral("XDG_SESSION_TYPE=wayland"), QStringLiteral("XDG_CURRENT_DESKTOP=KDE"),
         QStringLiteral("/usr/bin/meoarch-repair"), QStringLiteral("--live")}))
        setError(tr("Could not open Quick Repair. Return to the Live desktop to launch it."));
}
