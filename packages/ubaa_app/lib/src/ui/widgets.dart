/// 共享 UI 的稳定公开组件；实现分别归属独立 library。
export 'app/app_service/notices.dart'
    show
        AppServiceNotices,
        uiShowAnnouncement,
        uiShowReleaseNotes,
        uiShowUpdateDialog,
        uiShowUpdateRequired;
export 'app/app_service/privacy.dart'
    show PrivacyPolicyPage, uiShowPrivacyAgreement;
export 'app/app_service/settings.dart' show AppServiceControls;
export 'app/app_service/update_controls.dart'
    show AppUpdateControls, AppUpdateUiSnapshot, AppUpdateUiStage;
export 'app/login.dart' show UbaaLoginView;
export 'app/login_verification.dart' show UbaaCaptchaDialog;
export 'app/shell.dart'
    show UbaaMainShell, UbaaShellHost, WidgetNavigationState;
export 'app/splash.dart' show UbaaSigningOutView, UbaaSplashView;
export 'common/error_card.dart'
    show
        FriendlyErrorCard,
        UiDiagnosticsScope,
        UiIssueAccess,
        UiRecentIssue,
        UiReportPreview,
        uiDiagnosticsGuidance,
        uiShowDiagnosticsDialog,
        uiErrorDetailsAction;
export 'features/cgyy/lock_display.dart' show UbaaCgyyLockDisplayView;

export 'features/agenda/format.dart'
    show
        AgendaAccess,
        AgendaLiveState,
        AgendaPreloadSnapshot,
        SystemCalendarSyncAccess,
        agendaDefaultListQueryWindow;
