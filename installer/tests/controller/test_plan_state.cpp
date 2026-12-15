#include "../../app/installercontroller.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJSEngine>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>
#ifdef Q_OS_LINUX
#include <pwd.h>
#include <unistd.h>
#endif

// Only a disposable backend fixture is executed; no archinstall or disk access.
class PlanStateTests : public QObject
{
    Q_OBJECT
private:
    void write(const QString &path, const QByteArray &contents)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write(contents), contents.size());
        file.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
    }

    void configureFixture(const QTemporaryDir &fixture)
    {
        QVERIFY(fixture.isValid());
        qputenv("TMPDIR", fixture.path().toUtf8());
        qputenv("MEOARCH_INSTALLER_ROOT", fixture.path().toUtf8());
        qunsetenv("MEOARCH_INSTALLER_STATE_DIR");
        qunsetenv("MEO_TEST_DELAY_STAGE");
        qunsetenv("MEO_TEST_COMPLETE_EVENT");
    }

    void writeReadyBackend(const QString &directory)
    {
        const auto script = QByteArray(R"PY(
import json, os, pathlib, sys
stage = 'generator' if '--state-dir' in sys.argv else 'preflight'
state = pathlib.Path(sys.argv[sys.argv.index('--state-dir') + 1] if stage == 'generator'
                     else os.environ['MEOARCH_INSTALLER_STATE_DIR'])
if stage == 'generator':
    (state / 'generated').mkdir(exist_ok=True)
    secrets = json.loads((state / 'credential-input.json').read_text())
    (state / 'test-credential-hashes.json').write_text(json.dumps({
        'rootSet': bool(secrets.get('rootPasswordHash')),
        'same': secrets.get('rootPasswordHash') == secrets.get('userPasswordHash'),
    }))
    plan = {'schemaVersion': 2, 'repository': {'repositories': ['meo']},
            'package': {'packages': ['meo-desktop']}, 'applications': {'source': 'arch-official'}}
    (state / 'generated/install-plan.json').write_text(json.dumps(plan))
else:
    (state / 'preflight_status.json').write_text(json.dumps({'state': 'complete'}))
)PY");
        write(directory + "/backend/generate-config.py", script);
        write(directory + "/backend/archinstall-preflight.sh", "#!/usr/bin/env python3\n" + script);
    }

    void prepareReady(InstallerController &controller)
    {
        QSignalSpy account(&controller, &InstallerController::accountReady);
        controller.saveAccount("Disposable Test", "meotest", "meotest", "Fixture-Only-123!", "Fixture-Only-123!");
        QTRY_COMPARE(account.count(), 1);
        controller.prepareInstallation();
        QTRY_VERIFY(controller.readyToInstall());
    }

private slots:
    void rootPasswordDefaultsToUserPasswordAndCanBeSeparate()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        writeReadyBackend(fixture.path());
        const QString state = fixture.path() + QStringLiteral("/private-state");
        qputenv("MEOARCH_INSTALLER_STATE_DIR", state.toUtf8());
        InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-real-install")});
        prepareReady(controller);
        QFile hashes(state + QStringLiteral("/test-credential-hashes.json"));
        QVERIFY(hashes.open(QIODevice::ReadOnly));
        QVERIFY(hashes.readAll().contains("\"same\": true"));
        hashes.close();

        QSignalSpy account(&controller, &InstallerController::accountReady);
        controller.saveAccount("Disposable Test", "meotest", "meotest", "Fixture-Only-123!",
                               "Fixture-Only-123!", true, "Separate-Root-456!", "Separate-Root-456!");
        QTRY_COMPARE(account.count(), 1);
        controller.prepareInstallation();
        QTRY_VERIFY(controller.readyToInstall());
        QVERIFY(hashes.open(QIODevice::ReadOnly));
        const QByteArray result = hashes.readAll();
        QVERIFY(result.contains("\"rootSet\": true"));
        QVERIFY(result.contains("\"same\": false"));
        qunsetenv("MEOARCH_INSTALLER_STATE_DIR");
    }

    void privateStateDirectoryIsUsedForBackendAndBoundedLogs()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        writeReadyBackend(fixture.path());
        const QString state = fixture.path() + QStringLiteral("/private-state");
        qputenv("MEOARCH_INSTALLER_STATE_DIR", state.toUtf8());
        {
            InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-real-install")});
            prepareReady(controller);
            controller.confirmSummary();
            QVERIFY(QFileInfo::exists(state + QStringLiteral("/summary_confirmed")));
            QVERIFY(QFileInfo::exists(state + QStringLiteral("/generated/install-plan.json")));
            QCOMPARE(controller.installationLogPath(), state + QStringLiteral("/logs/install.log"));
            write(controller.installationLogPath(), QByteArray(70 * 1024, 'x') + "\nlast diagnostic\n");
            const QString details = controller.installationLogDetails();
            QCOMPARE(details.size(), 64 * 1024);
            QVERIFY(details.endsWith(QStringLiteral("last diagnostic\n")));
        }
        qunsetenv("MEOARCH_INSTALLER_STATE_DIR");
    }

    void javascriptSoftwareArraysAreMaterializedBeforeJsonPersistence()
    {
        InstallerController controller({});
        QJSEngine engine;
        const QJSValue components = engine.evaluate(
            QStringLiteral("['meo-desktop', 'meo-settings', 'omnistore-bin']"));
        QVERIFY(components.isArray());

        // This is the same generic-QVariant boundary used by QML. Without
        // materialisation, QJsonObject serializes this QJSValue as JSON null.
        controller.setSelection(QStringLiteral("software"), QStringLiteral("components"),
                                QVariant::fromValue(components));
        const QVariant stored = controller.selection(QStringLiteral("software"),
                                                     QStringLiteral("components"));
        QCOMPARE(stored.metaType(), QMetaType::fromType<QVariantList>());
        QCOMPARE(stored.toList(), (QVariantList{
            QStringLiteral("meo-desktop"), QStringLiteral("meo-settings"),
            QStringLiteral("omnistore-bin")}));
        const QJsonObject serialized = QJsonObject::fromVariantMap(
            QVariantMap{{QStringLiteral("components"), stored}});
        QCOMPARE(serialized.value(QStringLiteral("components")).toArray().toVariantList(),
                 stored.toList());

        controller.setSelection(QStringLiteral("software"), QStringLiteral("components"),
                                QVariant::fromValue(engine.evaluate(QStringLiteral("null"))));
        QVERIFY(controller.errorMessage().contains(QStringLiteral("software list is invalid")));
        QCOMPARE(controller.selection(QStringLiteral("software"), QStringLiteral("components")).toList(),
                 stored.toList());
    }

    void staleCompletion_data()
    {
        QTest::addColumn<QString>("delayedStage");
        QTest::newRow("generator") << "generator";
        QTest::newRow("preflight") << "preflight";
    }

    void staleCompletion()
    {
        QFETCH(QString, delayedStage);
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        QVERIFY(fixture.isValid());
        const auto directory = fixture.path();
        qputenv("TMPDIR", directory.toUtf8());
        qputenv("MEOARCH_INSTALLER_ROOT", directory.toUtf8());
        qputenv("MEO_TEST_DELAY_STAGE", delayedStage.toUtf8());
        const auto state = directory + "/meoarch-installer";
        const auto script = QByteArray(R"PY(
import json, os, pathlib, sys, time
stage = 'generator' if '--state-dir' in sys.argv else 'preflight'
state = pathlib.Path(sys.argv[sys.argv.index('--state-dir') + 1] if stage == 'generator'
                     else os.environ['MEOARCH_INSTALLER_STATE_DIR'])
if stage == os.environ['MEO_TEST_DELAY_STAGE']:
    (state / 'waiting').touch()
    deadline = time.monotonic() + 10
    while not (state / 'release').exists():
        if time.monotonic() > deadline:
            sys.exit(1)
        time.sleep(0.02)
if stage == 'generator':
    (state / 'generated').mkdir(exist_ok=True)
    plan = {'schemaVersion': 2, 'repository': {'repositories': ['meo']},
            'package': {'packages': ['meo-desktop']}, 'applications': {'source': 'arch-official'}}
    (state / 'generated/install-plan.json').write_text(json.dumps(plan))
else:
    (state / 'preflight_status.json').write_text(json.dumps({'state': 'complete'}))
(state / (stage + '-finished')).touch()
)PY");
        write(directory + "/backend/generate-config.py", script);
        write(directory + "/backend/archinstall-preflight.sh", "#!/usr/bin/env python3\n" + script);

        InstallerController controller({});
        QSignalSpy account(&controller, &InstallerController::accountReady);
        controller.saveAccount("Disposable Test", "meotest", "meotest", "Fixture-Only-123!", "Fixture-Only-123!");
        QTRY_COMPARE(account.count(), 1);
        controller.prepareInstallation();
        QTRY_VERIFY(QFile::exists(state + "/waiting"));
        controller.setSelection("software", "profile", "minimal");
        QVERIFY(!controller.readyToInstall());
        QVERIFY(controller.installPlan().isEmpty());
        QVERIFY(!QFile::exists(state + "/generated/install-plan.json"));
        // Retrying cannot create a second writer to the same state directory.
        controller.prepareInstallation();
        QVERIFY(controller.errorMessage().contains("previous preparation"));
        write(state + "/release", "continue");
        QTRY_VERIFY(QFile::exists(state + "/" + delayedStage + "-finished"));
        QTRY_VERIFY(!QFile::exists(state + "/generated/install-plan.json"));
        QTRY_VERIFY(!QFile::exists(state + "/preflight_status.json"));
        // Drain the completion signal; the stale callback must never revive ready.
        QTest::qWait(100);
        QVERIFY(!controller.readyToInstall());
        QVERIFY(controller.installPlan().isEmpty());
        controller.confirmSummary();
        QVERIFY(!QFile::exists(state + "/summary_confirmed"));
    }

    void backendExitRequiresVerifiedCompletionEvent()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        const QString directory = fixture.path();
        const QString state = directory + "/meoarch-installer";
        writeReadyBackend(directory);
        // A completion event from an old session must not authorize the next
        // backend process when it exits without producing a fresh terminal
        // event.
        write(state + "/logs/install-events.jsonl",
              "{\"event\":\"stage\",\"id\":\"complete\",\"progress\":100,\"message\":\"Old completion\"}\n");
        write(directory + "/backend/run-archinstall.sh", R"SH(#!/usr/bin/env bash
set -euo pipefail
state_dir="${MEOARCH_INSTALLER_STATE_DIR:?}"
mkdir -p "${state_dir}/logs"
count_file="${state_dir}/backend-start-count"
count=0
if [ -f "${count_file}" ]; then read -r count < "${count_file}"; fi
printf '%s\n' "$((count + 1))" > "${count_file}"
touch "${state_dir}/backend-started"
while [ ! -e "${state_dir}/backend-release" ]; do sleep 0.02; done
if [ "${MEO_TEST_COMPLETE_EVENT:-0}" = 1 ]; then
  printf '%s\n' '{"event":"stage","id":"complete","progress":100,"message":"Installation complete"}' >> "${state_dir}/logs/install-events.jsonl"
fi
)SH");

        InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-real-install")});
        prepareReady(controller);
        controller.confirmSummary();
        controller.startInstallation();
        QTRY_VERIFY(QFile::exists(state + "/backend-started"));
        QCOMPARE(controller.installationState(), QStringLiteral("running"));

        // A second activation must not start a second destructive backend.
        controller.startInstallation();
        QFile count(state + "/backend-start-count");
        QVERIFY(count.open(QIODevice::ReadOnly));
        QCOMPARE(QString::fromUtf8(count.readAll()).trimmed(), QStringLiteral("1"));
        QVERIFY(controller.errorMessage().contains(QStringLiteral("already running")));

        write(state + "/backend-release", "continue");
        QTRY_COMPARE(controller.installationState(), QStringLiteral("failed"));
        QVERIFY(controller.installationFailureDetails().contains(QStringLiteral("verified completion event")));
    }

    void backendCompletionEventAllowsComplete()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        qputenv("MEO_TEST_COMPLETE_EVENT", "1");
        const QString directory = fixture.path();
        const QString state = directory + "/meoarch-installer";
        writeReadyBackend(directory);
        write(directory + "/backend/run-archinstall.sh", R"SH(#!/usr/bin/env bash
set -euo pipefail
state_dir="${MEOARCH_INSTALLER_STATE_DIR:?}"
mkdir -p "${state_dir}/logs"
touch "${state_dir}/backend-started"
while [ ! -e "${state_dir}/backend-release" ]; do sleep 0.02; done
printf '%s\n' '{"event":"stage","id":"complete","progress":100,"message":"Installation complete"}' >> "${state_dir}/logs/install-events.jsonl"
)SH");

        InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-real-install")});
        prepareReady(controller);
        controller.confirmSummary();
        controller.startInstallation();
        QTRY_VERIFY(QFile::exists(state + "/backend-started"));
        write(state + "/backend-release", "continue");
        QTRY_COMPARE(controller.installationState(), QStringLiteral("complete"));
        QCOMPARE(controller.installationProgress(), 100);
    }

    void backendFailedToStartDoesNotLeaveRunningState()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        const QString directory = fixture.path();
        writeReadyBackend(directory);
        const QString backend = directory + "/backend/run-archinstall.sh";
        write(backend, "#!/usr/bin/env bash\nexit 0\n");
        QFile backendFile(backend);
        QVERIFY(backendFile.setPermissions(QFile::ReadOwner | QFile::WriteOwner));

        InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-real-install")});
        prepareReady(controller);
        controller.confirmSummary();
        controller.startInstallation();
        QTRY_COMPARE(controller.installationState(), QStringLiteral("failed"));
        QVERIFY(controller.installationFailureDetails().contains(QStringLiteral("could not be started")));
    }

    void accountHashAndPowerActionsHaveControllerGuards()
    {
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        writeReadyBackend(fixture.path());

        InstallerController controller({QStringLiteral("--production"), QStringLiteral("--enable-system-actions")});
        QSignalSpy account(&controller, &InstallerController::accountReady);
        controller.saveAccount("Disposable Test", "meotest", "meotest", "Fixture-Only-123!", "Fixture-Only-123!");
        controller.prepareInstallation();
        QVERIFY(controller.errorMessage().contains(QStringLiteral("still being prepared")));
        // A second account save supersedes the first asynchronous hash result.
        controller.saveAccount("Disposable Test", "meotest", "meotest", "Fixture-Only-456!", "Fixture-Only-456!");
        QTRY_COMPARE(account.count(), 1);
        QTest::qWait(100);
        QCOMPARE(account.count(), 1);

        controller.requestRestart();
        QVERIFY(controller.errorMessage().contains(QStringLiteral("only after target validation")));
        controller.requestShutdown();
        QVERIFY(controller.errorMessage().contains(QStringLiteral("only after target validation")));
    }

    void productionDiagnosticConsoleDropsPrivilegeAndCapabilities()
    {
#ifdef Q_OS_LINUX
        if (geteuid() != 0)
            QSKIP("Privilege-drop execution requires a disposable root CI container");
        const passwd *live = getpwnam("live");
        QVERIFY2(live && live->pw_uid != 0, "Disposable CI must provide a non-root live user");
        const QString expectedUid = QString::number(live->pw_uid);
        QTemporaryDir fixture(QStringLiteral("/tmp/meo-controller-XXXXXX"));
        configureFixture(fixture);
        InstallerController controller({QStringLiteral("--production")});
        QVERIFY(controller.diagnosticConsoleAvailable());
        controller.runDiagnosticCommand(QStringLiteral(
            "id -u; test -t 0 && echo tty; cd /tmp; export MEO_TEST=123; printf '%s\\n' \"$MEO_TEST\"; pwd; "
            "awk '/^(CapBnd|CapInh|CapAmb|NoNewPrivs):/ {print}' /proc/self/status"));
        QTRY_VERIFY_WITH_TIMEOUT(controller.diagnosticConsoleOutput().contains(QStringLiteral("tty")), 10000);
        const QString output = controller.diagnosticConsoleOutput();
        const QRegularExpression uidPattern(
            QStringLiteral("(?:^|\\n|(?:\\$|#)\\s+)%1\\r?\\n").arg(QRegularExpression::escape(expectedUid)));
        QVERIFY2(output.contains(uidPattern), qPrintable(output));
        QVERIFY2(output.contains(QStringLiteral("CapBnd:\t0000000000000000")), qPrintable(output));
        QVERIFY2(output.contains(QStringLiteral("CapInh:\t0000000000000000")), qPrintable(output));
        QVERIFY2(output.contains(QStringLiteral("CapAmb:\t0000000000000000")), qPrintable(output));
        QVERIFY2(output.contains(QStringLiteral("NoNewPrivs:\t1")), qPrintable(output));
        QVERIFY(controller.diagnosticConsoleRunning());
        controller.writeDiagnosticInput(QStringLiteral("echo $MEO_TEST\n"));
        QTRY_VERIFY_WITH_TIMEOUT(controller.diagnosticConsoleOutput().count(QStringLiteral("123")) >= 2, 5000);
#else
        QSKIP("Diagnostic privilege boundary is a Linux runtime contract");
#endif
    }
};

QTEST_GUILESS_MAIN(PlanStateTests)
#include "test_plan_state.moc"
