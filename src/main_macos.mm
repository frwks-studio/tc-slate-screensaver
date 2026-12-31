// 메뉴 막대에 있다가 자리를 비우면 모든 모니터를 슬레이트로 덮는다
#include "settingsdialog.h"
#include "slate.h"
#include <QAbstractButton>
#include <QApplication>
#include <QComboBox>
#include <QFile>
#include <QFormLayout>
#include <QLabel>
#include <QLineF>
#include <QMenu>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPainter>
#include <QPointer>
#include <QScreen>
#include <QSettings>
#include <QSvgRenderer>
#include <QSystemTrayIcon>
#include <algorithm>
#include <memory>
#include <optional>
#include <vector>
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <ServiceManagement/ServiceManagement.h>

constexpr double MOVE_LIMIT_PX = 10; // 책상 진동 같은 작은 움직임은 무시한다
constexpr int EXIT_LIMIT_MS = 2000;
constexpr int START_DEFAULT = 5;
constexpr int START_MINUTES[] = {0, 1, 2, 5, 10, 15, 30, 60}; // 0은 자동으로 시작하지 않음

// 공용 options.cpp와 같은 파일에 macOS판에만 있는 값을 더한다
static QSettings extra() { return QSettings(QSettings::IniFormat, QSettings::UserScope, "tc-slate-screensaver", "options"); }
static int startMinutes() { return extra().value("startAfter", START_DEFAULT).toInt(); }

// 로그인할 때 자동 실행. 옵션 파일에 적지 않고 macOS에 등록된 상태를 그대로 쓴다
static bool loginOn() { return SMAppService.mainAppService.status == SMAppServiceStatusEnabled; }

static bool setLogin(bool on)
{
    SMAppService *service = SMAppService.mainAppService;
    on ? [service registerAndReturnError:nil] : [service unregisterAndReturnError:nil];
    if (service.status == SMAppServiceStatusRequiresApproval)
        [SMAppService openSystemSettingsLoginItems]; // 시스템 설정에서 꺼 둔 경우 직접 켜야 한다
    return loginOn() == on;
}

// 처음 실행할 때 한 번만 켠다. 응용 프로그램 폴더로 옮기기 전이면 옮긴 뒤에 켠다
static void turnOnLoginOnce()
{
    QSettings s = extra();
    if (s.contains("loginSet") || !QCoreApplication::applicationDirPath().contains("/Applications/"))
        return;
    setLogin(true);
    s.setValue("loginSet", true);
}

class Switch : public QAbstractButton
{
public:
    Switch(const char *name, bool on)
    {
        setCheckable(true);
        setChecked(on);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName(name);
    }
    QSize sizeHint() const override { return {38, 22}; }

protected:
    void paintEvent(QPaintEvent *) override
    {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(hasFocus() ? QPen(palette().highlight(), 1) : QPen(Qt::NoPen));
        p.setBrush(isChecked() ? palette().highlight() : palette().mid());
        p.drawRoundedRect(QRectF(0.5, 0.5, 37, 21), 10.5, 10.5);
        p.setPen(Qt::NoPen);
        p.setBrush(Qt::white);
        p.drawEllipse(QRectF(isChecked() ? 18.5 : 2.5, 2.5, 17, 17));
    }
};

class MacSettings : public SettingsDialog
{
public:
    MacSettings() : SettingsDialog(Options::load())
    {
        auto *form = static_cast<QFormLayout *>(layout());
        auto *language = findChild<QComboBox *>();
        auto *startLabel = new QLabel, *loginLabel = new QLabel;
        for (int m : START_MINUTES)
            m_start->addItem({}, m);
        m_start->setCurrentIndex(std::max(0, m_start->findData(startMinutes())));
        const auto translate = [=](int korean) {
            startLabel->setText(korean ? "자동 시작" : "Start after");
            loginLabel->setText(korean ? "로그인할 때 자동 실행" : "Open at login");
            for (int i = 0; i < m_start->count(); ++i) {
                const int m = START_MINUTES[i];
                m_start->setItemText(i, m ? QString(korean ? "%1분" : "%1 min").arg(m) : korean ? "안 함" : "Never");
            }
        };
        translate(language->currentIndex());
        connect(language, &QComboBox::currentIndexChanged, this, translate);
        form->insertRow(1, startLabel, m_start);
        form->insertRow(2, loginLabel, m_login);
        setAttribute(Qt::WA_DeleteOnClose);
    }
    void accept() override
    {
        if (m_login->isChecked() != loginOn() && !setLogin(m_login->isChecked())) {
            QMessageBox::warning(this, windowTitle(), options().korean ? "로그인할 때 자동 실행을 바꾸지 못했습니다. 시스템 설정의 로그인 항목을 확인해 주세요."
                                                                       : "Could not change Open at login. Check Login Items in System Settings.");
            return;
        }
        QSettings s = extra();
        s.setValue("startAfter", m_start->currentData());
        s.sync();
        SettingsDialog::accept();
    }

private:
    QComboBox *m_start = new QComboBox;
    Switch *m_login = new Switch("Open at login", loginOn());
};

static QIcon trayIcon()
{
    QImage icon(36, 36, QImage::Format_ARGB32_Premultiplied); // 18x18pt, 레티나 2배
    icon.setDevicePixelRatio(2);
    icon.fill(Qt::transparent);
    QPainter p(&icon);
    QSvgRenderer svg(QString(":/assets/macos/menubar-icon.svg"));
    QRectF box(QPointF(), svg.viewBoxF().size()); // 파일의 1단위를 1pt로 가운데에 그린다
    box.moveCenter({9, 9});
    svg.render(&p, box);
    p.end();
    // macOS는 색을 버리고 투명도만 쓰므로 흰 부분은 투명하게 뚫는다
    for (int y = 0; y < icon.height(); ++y)
        for (int x = 0; x < icon.width(); ++x) {
            const QRgb c = icon.pixel(x, y);
            icon.setPixelColor(x, y, QColor(0, 0, 0, qAlpha(c) * (255 - qGray(c)) / 255));
        }
    QIcon mask(QPixmap::fromImage(icon));
    mask.setIsMask(true); // 밝은·어두운 메뉴 막대에 맞춰 색이 바뀐다
    return mask;
}

class App : public QObject
{
public:
    App()
    {
        QFile wav(":/clap.wav");
        if (wav.open(QIODevice::ReadOnly))
            m_player = [[AVAudioPlayer alloc] initWithData:wav.readAll().toNSData() error:nil];

        m_tray.setIcon(trayIcon());
        m_tray.setToolTip("TC SLATE");
        m_startAction = m_menu.addAction({}, this, [this] { start(); });
        m_settingsAction = m_menu.addAction({}, this, [this] { showSettings(); });
        m_menu.addSeparator();
        m_quitAction = m_menu.addAction({}, qApp, &QCoreApplication::quit);
        m_tray.setContextMenu(&m_menu);
        translateMenu();
        m_tray.show();

        m_idle.setSingleShot(true);
        connect(&m_idle, &QTimer::timeout, this, [this] { checkIdle(); });
        checkIdle();

        // 화면이 꺼지거나 잠기거나 모니터 구성이 바뀌면 바로 치운다
        connect(qApp, &QGuiApplication::screenAdded, this, [this] { stop(); });
        connect(qApp, &QGuiApplication::screenRemoved, this, [this] { stop(); });
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceScreensDidSleepNotification object:nil
                                                                     queue:nil usingBlock:^(NSNotification *) { stop(); }];
        // 다른 사용자로 바뀐 동안에도 켜지 않는다
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceSessionDidResignActiveNotification object:nil
                                                                     queue:nil usingBlock:^(NSNotification *) { m_away = true; stop(); }];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceSessionDidBecomeActiveNotification object:nil
                                                                     queue:nil usingBlock:^(NSNotification *) { m_away = false; }];
        NSDistributedNotificationCenter *center = NSDistributedNotificationCenter.defaultCenter;
        [center addObserverForName:@"com.apple.screenIsLocked" object:nil queue:nil
                        usingBlock:^(NSNotification *) { m_locked = true; stop(); }];
        [center addObserverForName:@"com.apple.screenIsUnlocked" object:nil queue:nil
                        usingBlock:^(NSNotification *) { m_locked = false; }];
        qApp->installEventFilter(this);
    }

    void showSettings()
    {
        if (!m_settings) {
            m_settings = new MacSettings;
            connect(m_settings, &QDialog::accepted, this, [this] { translateMenu(); checkIdle(); });
        }
        m_settings->show();
        m_settings->raise();
        [NSApp activateIgnoringOtherApps:YES];
    }

    void start()
    {
        if (!m_slates.empty() || m_locked || m_away)
            return;
        if (m_settings)
            m_settings->close();
        const Options options = Options::load();
        for (QScreen *screen : QGuiApplication::screens()) {
            auto &slate = m_slates.emplace_back(std::make_unique<SlateWidget>(options));
            slate->setWindowFlags(Qt::FramelessWindowHint | Qt::NoDropShadowWindowHint);
            slate->setCursor(Qt::BlankCursor);
            slate->setMouseTracking(true);
            slate->setGeometry(screen->geometry());
            NSWindow *window = ((__bridge NSView *)reinterpret_cast<void *>(slate->winId())).window;
            window.level = NSScreenSaverWindowLevel;
            window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary
                                        | NSWindowCollectionBehaviorStationary;
            slate->show();
        }
        [NSApp activateIgnoringOtherApps:YES];
        m_slates.front()->activateWindow();
        if (options.sound) {
            connect(m_slates.front().get(), &SlateWidget::clapSound, this, [this] { [m_player play]; }); // 소리는 한 번만
            [m_player prepareToPlay];
        }
        connect(m_slates.front().get(), &SlateWidget::finished, this, [this] { stop(); }, Qt::QueuedConnection);
        m_idle.stop();
        m_start.reset();
        m_leaving = false;
    }

protected:
    bool eventFilter(QObject *object, QEvent *event) override
    {
        if (!m_slates.empty()) {
            switch (event->type()) {
            case QEvent::MouseMove: {
                // 창이 뜰 때 움직이지 않아도 신호가 올 수 있어서 처음 위치와 비교한다
                const QPointF pos = static_cast<QMouseEvent *>(event)->globalPosition();
                if (!m_start)
                    m_start = pos;
                if (QLineF(*m_start, pos).length() > MOVE_LIMIT_PX)
                    leave();
                break;
            }
            case QEvent::MouseButtonPress:
            case QEvent::Wheel:
            case QEvent::KeyPress:
                leave();
                break;
            default:
                break;
            }
        }
        return QObject::eventFilter(object, event);
    }

private:
    void translateMenu()
    {
        const bool ko = Options::load().korean;
        m_startAction->setText(ko ? "지금 시작" : "Start Now");
        m_settingsAction->setText(ko ? "설정…" : "Settings…");
        m_quitAction->setText(ko ? "TC SLATE 종료" : "Quit TC SLATE");
    }

    void leave()
    {
        if (m_leaving)
            return;
        m_leaving = true;
        QTimer::singleShot(EXIT_LIMIT_MS, this, [this] { if (m_leaving) stop(); });
        for (auto &slate : m_slates)
            slate->playExit();
    }

    void stop()
    {
        if (m_slates.empty())
            return;
        m_leaving = false;
        m_slates.clear();
        [NSApp hide:nil]; // 쓰던 앱으로 돌아간다
        checkIdle();
    }

    // 남은 시간만큼만 기다렸다가 다시 보므로 평소에는 거의 깨어나지 않는다
    void checkIdle()
    {
        m_idle.stop();
        const int minutes = startMinutes();
        if (!minutes || !m_slates.empty())
            return;
        const double left = minutes * 60 - CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
        if (left > 0)
            return m_idle.start(int(left * 1000) + 500);
        if (m_locked || m_away || CGDisplayIsAsleep(CGMainDisplayID()) || videoPlaying())
            return m_idle.start(30000);
        start();
    }

    // 동영상처럼 화면을 켜 두라고 요청한 앱이 있으면 시작하지 않는다
    static bool videoPlaying()
    {
        CFDictionaryRef status = nullptr;
        if (IOPMCopyAssertionsStatus(&status) != kIOReturnSuccess)
            return false;
        NSDictionary *d = CFBridgingRelease(status);
        return [d[(__bridge NSString *)kIOPMAssertionTypePreventUserIdleDisplaySleep] intValue] > 0;
    }

    std::vector<std::unique_ptr<SlateWidget>> m_slates;
    QPointer<MacSettings> m_settings;
    QMenu m_menu;
    QSystemTrayIcon m_tray;
    QAction *m_startAction, *m_settingsAction, *m_quitAction;
    QTimer m_idle;
    AVAudioPlayer *m_player = nil;
    std::optional<QPointF> m_start;
    bool m_leaving = false, m_locked = false, m_away = false;
};

int main(int argc, char **argv)
{
    QApplication app(argc, argv);
    QApplication::setQuitOnLastWindowClosed(false);
    turnOnLoginOnce();
    const App saver;
    return app.exec();
}
