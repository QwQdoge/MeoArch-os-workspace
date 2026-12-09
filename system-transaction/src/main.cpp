#include "systemtransactionservice.h"

#include <QCoreApplication>
#include <QDBusConnection>
#include <QSocketNotifier>
#include <QTextStream>

#include <csignal>
#include <sys/socket.h>
#include <unistd.h>

namespace {
int g_signalPipe[2] = {-1, -1};

void handleTerminationSignal(int)
{
    if (g_signalPipe[0] >= 0) {
        const char byte = 1;
        const ssize_t ignored = ::write(g_signalPipe[0], &byte, sizeof(byte));
        Q_UNUSED(ignored);
    }
}

void installTerminationHandlers(QCoreApplication &application)
{
    if (::socketpair(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0, g_signalPipe) != 0)
        return;

    auto *notifier = new QSocketNotifier(g_signalPipe[1], QSocketNotifier::Read, &application);
    QObject::connect(notifier, &QSocketNotifier::activated, &application, [notifier] {
        notifier->setEnabled(false);
        char buffer[16];
        while (::read(g_signalPipe[1], buffer, sizeof(buffer)) > 0) {}
        QCoreApplication::quit();
    });
    QObject::connect(&application, &QCoreApplication::aboutToQuit, [] {
        for (int &fd : g_signalPipe) {
            if (fd >= 0) {
                ::close(fd);
                fd = -1;
            }
        }
    });

    struct sigaction action {};
    action.sa_handler = handleTerminationSignal;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_RESTART;
    ::sigaction(SIGTERM, &action, nullptr);
    ::sigaction(SIGINT, &action, nullptr);
}
} // namespace

int main(int argc, char **argv)
{
    QCoreApplication application(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("MeoArch"));
    QCoreApplication::setApplicationName(QStringLiteral("SystemTransactionService"));
    installTerminationHandlers(application);

    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        QTextStream(stderr) << "Unable to connect to the system bus.\n";
        return 1;
    }
    if (!bus.registerService(QStringLiteral("org.meo.SystemTransaction1"))) {
        QTextStream(stderr) << "Unable to own org.meo.SystemTransaction1 on the system bus.\n";
        return 2;
    }

    SystemTransactionService service;
    if (!bus.registerObject(QStringLiteral("/org/meo/SystemTransaction1"), &service,
                            QDBusConnection::ExportAllSlots)) {
        QTextStream(stderr) << "Unable to export /org/meo/SystemTransaction1.\n";
        return 3;
    }

    return application.exec();
}
