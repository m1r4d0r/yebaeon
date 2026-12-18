#import <Cocoa/Cocoa.h>
#import "YB2Engine.h"
#import "YB2Server.h"
#import "YB2Receipt.h"
#import "YB2Update.h"
#import "YBDocumentComparison.h"
#import "PP6Core.h"

// 예배온 Sync 2: 데일리 창 하나 + 메뉴 막대 상주.
// - Mac 파일을 바꾸는 일은 모두 [적용]으로만 한다: 받기, 서버 휴지통 예배 빼기, 문서 이름 바꾸기·휴지통.
//   원격 지원 시간(Mac 앞에서 연 60분)에는 관리자가 웹에서 같은 버튼을 누를 수 있다.
// - 올리기(서버에 더하기만 함): Mac에서만 바뀐 문서·순서·사용일, Mac에서 만든 예배, 예배가 가리키는 Mac 새 문서와 그 문서의 새 이미지.
//   [적용]은 고른 줄의 올리기·받기를 함께 한다. 오른쪽 클릭 강제 동작은 예약해 두었다가 [적용] 때 같이 하고, 끝나면 한 번만 다시 비교한다.
// - 상주: 15분마다 변경 일지만 묻고(요청 1번), 바뀐 것이 있을 때만 비교해 창에 보여 준다. 적용하지 않는다.
//   PP6가 닫히면 Mac 수정분과 문서 폴더의 새 문서를 올린다. 잠자기에서 깨면 다시 확인한다.
// - 현황: 비교 결과·PP6 상태·마지막 오류를 서버에 올려 Studio에서 본다.
static NSString *const kOrigin = @"https://yebaeon.grace-jean-p.workers.dev";
#ifdef YB2_MANUAL_CAPTURE
// 설명서 그림 전용 빌드(capture.command): 로컬 Worker 주소·시험 폴더·입장 정보를 환경 변수로 받고, 비교가 끝나면 창을 PNG로 저장한 뒤 끝난다. 배포 앱에는 들어가지 않는다.
static NSString *Env(NSString *key) { const char *value = getenv(key.UTF8String); return value ? [NSString stringWithUTF8String:value] : nil; }
#define YB2_ORIGIN Env(@"YB2_CAPTURE_ORIGIN")
#else
#define YB2_ORIGIN kOrigin
#endif
static NSString *const kRootKey = @"documentsRoot", *const kPlaylistKey = @"playlistPath";
static NSString *const kResidentKey = @"residentMode";
// PP6가 켜진 것을 본 뒤 종료 뒤 올리기를 아직 못 함(PP6를 닫지 않고 Mac을 끔). 다음 시작 때 PP6가 꺼져 있으면 이어서 한다.
static NSString *const kQuitPendingKey = @"presenterQuitPending", *const kQuitApplyKey = @"quitApplyReservation";
static NSString *const kAgentLabel = @"org.yebaeon.sync2";
static const NSTimeInterval kResidentInterval = 15 * 60;

@interface YB2App : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSMenuDelegate>
@property(nonatomic) NSWindow *window;
@property(nonatomic) NSTextField *connectionLabel, *rootLabel, *playlistLabel, *statusLabel, *presenterLabel;
@property(nonatomic) NSTableView *table;
@property(nonatomic) NSTextView *detailLabel;   // 고른 줄의 할 일과 문서 이름(길면 스크롤)
@property(nonatomic) NSButton *compareButton, *applyButton, *reviewButton;
// 오른쪽 클릭으로 예약한 강제 동작 {kind:"document"|"order", key(예배 줄), path|fromServer, action, label}. [적용] 때 함께 돈다.
@property(nonatomic) NSMutableArray *reservations;
// PP6를 닫으면 적용: 예약할 때 고른 예배 줄(RowID)과 강제 동작. PP6 종료 뒤 올리기·비교가 끝나면 그때 줄로 다시 맞춰 적용한다.
// 설정에 남겨 두어 Sync를 다시 켜거나 Mac을 껐다 켜도 이어진다(storeQuitKeys:forced:).
@property(nonatomic) NSArray *quitKeys, *quitForced;
// 예약할 때 고른 양쪽 수정 문서 처리: {choice: "server"|"mac"|"skip", paths:[경로…]}. 예약과 함께 설정에 남는다.
@property(nonatomic) NSDictionary *quitConflict;
// 정리 창: 전체 확인과 비교가 만든 목록. 아무도 안 눌러도 아무 일도 생기지 않는다.
@property(nonatomic) NSWindow *organizer;
@property(nonatomic) NSTableView *organizerTable;
@property(nonatomic) NSTextField *organizerStatus, *organizerTitle, *organizerHint;
@property(nonatomic) BOOL organizerDirty;   // 정리 창에서 Mac·서버를 바꿨다: 닫을 때 다시 비교
@property(nonatomic) NSMutableArray *organizerRows;    // {list, title, path, detail, item}
@property(nonatomic) NSDictionary *organizerButtons;   // 동작 이름 → 버튼
@property(nonatomic) NSTextField *backupLabel;         // 정리 창 아래 "백업 n회 · nMB"
@property(nonatomic) NSButton *backupCleanButton, *reviewCopyButton;
@property(nonatomic) NSDictionary *backupInfo;         // 마지막으로 센 백업 {count, bytes, keep, keepBytes}
@property(nonatomic) BOOL copyingReview;
// 그림 보기 창: 이미지 보충은 서버 원본, 외부 참조는 이 Mac의 파일. 열어 둔 채 다른 그림 줄을 고르면 바뀐다.
@property(nonatomic) NSPanel *previewPanel;
@property(nonatomic) NSImageView *previewImage;
@property(nonatomic) NSTextField *previewLabel;
@property(nonatomic, copy) NSString *previewKey;
@property(nonatomic) NSCache *previewCache;
@property(nonatomic) YB2Server *server;
@property(nonatomic) NSStatusItem *statusItem;
@property(nonatomic) NSDate *lastFullCompare;        // 서버에 변경 일지가 없을 때(배포 전) 1시간에 한 번만 비교하기 위해
@property(nonatomic) YB2Engine *engine;
@property(nonatomic) NSMutableArray *rows;           // compare 결과 + @"checked"
@property(nonatomic) BOOL busy;
// 대기 폴더 미리 받기: PP6가 켜져 있는 동안 적용 예약한 일괄 작업 묶음을 조금씩 받아 둔다. busy와 따로 돈다(같은 작업 줄에서 차례로).
@property(nonatomic) BOOL prefetching, prefetchHalted;   // halted: 이번 비교 결과로는 더 받을 수 없음(다음 비교까지 쉼)
@property(nonatomic) NSDate *prefetchRetryAt;           // 서버에 닿지 못했다: 이때까지 쉰다
@property(nonatomic) NSMutableDictionary *prefetchProgress;   // 줄 key → {total, ready, failed}
@property(nonatomic) BOOL checking;
// 업데이트: 새 빌드가 있을 때만 표 위에 노란 줄. [지금 설치]를 눌러야 바뀐다.
@property(nonatomic) NSScrollView *tableScroll;
@property(nonatomic) NSView *updateBar;
@property(nonatomic) NSTextField *updateLabel;
@property(nonatomic) NSButton *updateButton;
@property(nonatomic) NSDictionary *pendingRelease;           // 서버의 새 빌드(지금보다 새로울 때만)
@property(nonatomic) NSInteger dismissedBuild;        // [나중에]를 누른 빌드(이번 실행 동안 숨김)
@property(nonatomic) NSDate *lastUpdateCheck;
@property(nonatomic) NSMenuItem *statusUpdateItem, *statusLineItem, *appUpdateItem;
@property(nonatomic) NSDate *lastCycleAt;             // 마지막으로 서버를 확인한 때(메뉴 막대 상태 줄)               // 전체 확인이 뒤에서 도는 중(데일리 창은 잠그지 않는다)
@property(nonatomic) NSUInteger startupAttempt;
@property(nonatomic) dispatch_queue_t work;
// 현황·원격 지원
@property(nonatomic, copy) NSString *summary;          // 데일리 창 아래 요약 한 줄
@property(nonatomic, copy) NSString *lastError;
@property(nonatomic) NSMutableArray *recentLog;        // 최근 기록 30줄(현황에 함께 올림)
@property(nonatomic, copy) NSString *statusHash;
@property(nonatomic) NSDate *statusSentAt;
@property(nonatomic) BOOL statusSending;
@property(nonatomic) NSNumber *presenterSeen;
@property(nonatomic) NSDate *supportUntil;             // 원격 지원 끝 시각(nil = 꺼짐)
@property(nonatomic) NSTimer *supportTimer;
@property(nonatomic) BOOL supportPolling, remoteRunning;
@property(nonatomic) NSMutableArray *remoteQueue;      // 가져와서 아직 하지 않은 명령
@property(nonatomic, copy) NSString *supportNote, *supportMessage;
@property(nonatomic) NSView *supportBar;
@property(nonatomic) NSTextField *supportLabel;
@end

@implementation YB2App

#pragma mark - 설정

- (NSString *)root {
#ifdef YB2_MANUAL_CAPTURE
    return Env(@"YB2_CAPTURE_ROOT");
#endif
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:kRootKey];
    return value.length ? value : [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ProPresenter6"];
}
- (NSURL *)playlistURL {
#ifdef YB2_MANUAL_CAPTURE
    return [NSURL fileURLWithPath:Env(@"YB2_CAPTURE_PLAYLIST")];
#endif
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:kPlaylistKey];
    if (!value.length) value = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/RenewedVision/ProPresenter6/Playlists/기본 .pro6pl"];
    return [NSURL fileURLWithPath:value];
}
- (BOOL)resident { return [NSUserDefaults.standardUserDefaults objectForKey:kResidentKey] ? [NSUserDefaults.standardUserDefaults boolForKey:kResidentKey] : YES; }
- (NSString *)profile {
#ifdef YB2_MANUAL_CAPTURE
    return Env(@"YB2_CAPTURE_PROFILE");
#endif
    NSString *identity = YBHash([[NSString stringWithFormat:@"%@\n%@", YB2_ORIGIN, self.root] dataUsingEncoding:NSUTF8StringEncoding]);
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/YebaeOn Sync 2"] stringByAppendingPathComponent:[identity substringToIndex:16]];
}
- (void)rebuildEngine {
    self.engine = [[YB2Engine alloc] initWithServer:self.server root:self.root playlist:self.playlistURL profile:self.profile];
    __weak YB2App *weak = self;
    self.engine.progress = ^(NSString *message) { dispatch_async(dispatch_get_main_queue(), ^{ weak.statusLabel.stringValue = message; if (weak.checking) weak.organizerStatus.stringValue = message; }); };
    self.rootLabel.stringValue = [@"문서 폴더  " stringByAppendingString:self.root];
    self.playlistLabel.stringValue = [@"재생목록  " stringByAppendingString:self.playlistURL.path];
}

#pragma mark - 화면

static NSTextField *Label(NSString *text, NSRect frame, CGFloat size) {
    NSTextField *label = [[NSTextField alloc] initWithFrame:frame];
    label.stringValue = text; label.editable = NO; label.bordered = NO; label.drawsBackground = NO; label.selectable = NO;
    label.font = [NSFont systemFontOfSize:size]; label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    label.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    return label;
}
static NSButton *Button(NSString *title, NSRect frame, id target, SEL action) {
    NSButton *button = [[NSButton alloc] initWithFrame:frame];
    button.title = title; button.bezelStyle = NSBezelStyleRounded; button.target = target; button.action = action;
    button.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    return button;
}
- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 820, 520);
    self.window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"예배온 Sync 2"; self.window.minSize = NSMakeSize(700, 400);
    self.window.releasedWhenClosed = NO;   // 상주 중에는 창을 닫아도 메뉴 막대에서 다시 연다
    [self.window center];
    NSView *content = self.window.contentView; CGFloat w = frame.size.width, h = frame.size.height;

    self.connectionLabel = Label(@"서버 연결 확인 중", NSMakeRect(16, h - 32, w - 380, 18), 12);
    self.rootLabel = Label(@"", NSMakeRect(16, h - 54, w - 120, 18), 12);
    self.playlistLabel = Label(@"", NSMakeRect(16, h - 76, w - 120, 18), 12);
    NSButton *rootChange = Button(@"변경…", NSMakeRect(w - 96, h - 58, 80, 24), self, @selector(chooseRoot:));
    NSButton *playlistChange = Button(@"변경…", NSMakeRect(w - 96, h - 80, 80, 24), self, @selector(choosePlaylist:));
    rootChange.autoresizingMask = playlistChange.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [content addSubview:self.connectionLabel]; [content addSubview:self.rootLabel]; [content addSubview:self.playlistLabel];
    [content addSubview:rootChange]; [content addSubview:playlistChange];

    // 표 아래: 고른 줄의 자세한 설명(문서 이름별로 무엇을 하는지)
    NSScrollView *detailScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 48, w - 32, 60)];
    detailScroll.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin; detailScroll.hasVerticalScroller = YES; detailScroll.drawsBackground = NO; detailScroll.borderType = NSNoBorder;
    self.detailLabel = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, w - 48, 60)];
    self.detailLabel.editable = NO; self.detailLabel.selectable = YES; self.detailLabel.drawsBackground = NO; self.detailLabel.font = [NSFont systemFontOfSize:11];
    self.detailLabel.textColor = NSColor.secondaryLabelColor; self.detailLabel.verticallyResizable = YES; self.detailLabel.autoresizingMask = NSViewWidthSizable;
    self.detailLabel.textContainer.widthTracksTextView = YES; self.detailLabel.string = @"줄을 누르면 할 일과 문서 이름이 여기에 나옵니다.";
    detailScroll.documentView = self.detailLabel; [content addSubview:detailScroll];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 114, w - 32, h - 202)]; self.tableScroll = scroll;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; scroll.hasVerticalScroller = YES; scroll.borderType = NSBezelBorder;
    self.table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    self.table.dataSource = self; self.table.delegate = self;
    NSMenu *force = [NSMenu new]; force.delegate = self; force.autoenablesItems = NO; self.table.menu = force;   // 오른쪽 클릭: 문서별 강제 동작
    self.table.rowHeight = 22; self.table.allowsMultipleSelection = NO;
    self.table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    NSArray *columns = @[@[@"checked", @"적용", @44], @[@"name", @"예배", @200], @[@"status", @"바뀐 것", @300], @[@"updated", @"서버 저장", @200]];
    for (NSArray *spec in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:spec[0]];
        column.title = spec[1]; column.width = [spec[2] doubleValue]; column.editable = [spec[0] isEqual:@"checked"];
        if ([spec[0] isEqual:@"checked"]) { NSButtonCell *cell = [NSButtonCell new]; [cell setButtonType:NSButtonTypeSwitch]; cell.title = @""; column.dataCell = cell; }
        [self.table addTableColumn:column];
    }
    scroll.documentView = self.table; [content addSubview:scroll];

    // 상태 줄은 PP6 표시 앞에서 끝난다(길면 가운데를 줄인다). PP6 표시는 [다시 비교] 바로 왼쪽.
    self.statusLabel = Label(@"", NSMakeRect(16, 16, w - 456, 18), 12); self.statusLabel.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    self.presenterLabel = Label(@"", NSMakeRect(w - 430, 16, 110, 18), 12); self.presenterLabel.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin; self.presenterLabel.alignment = NSTextAlignmentRight;
    self.compareButton = Button(@"다시 비교", NSMakeRect(w - 306, 10, 110, 28), self, @selector(compareNow:));
    self.applyButton = Button(@"적용", NSMakeRect(w - 186, 10, 170, 28), self, @selector(applyNow:));
    self.applyButton.keyEquivalent = @"\r"; self.applyButton.enabled = NO;
    [content addSubview:self.statusLabel]; [content addSubview:self.presenterLabel]; [content addSubview:self.compareButton]; [content addSubview:self.applyButton];
    // "확인 필요 n · 정리 열기" 한 줄. n=0이면 숨긴다.
    self.reviewButton = Button(@"", NSMakeRect(w - 356, h - 34, 244, 24), self, @selector(showOrganizer:));
    self.reviewButton.bezelStyle = NSBezelStyleRecessed; self.reviewButton.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin; self.reviewButton.hidden = YES;
    [content addSubview:self.reviewButton];
    NSButton *studio = Button(@"Studio 열기", NSMakeRect(w - 106, h - 34, 90, 24), self, @selector(openStudio:));
    studio.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin; [content addSubview:studio];
    // 새 버전 줄(표 바로 위). 보일 때만 표를 그만큼 줄인다.
    // 새 버전 줄: 노란 바탕(NSBox)은 뒤에 깔고, 글·버튼은 바탕 밖의 보통 칸에 둔다(NSBox 안에 두면 위아래가 잘린다).
    self.updateBar = [[NSView alloc] initWithFrame:NSMakeRect(16, h - 124, w - 32, 36)];
    self.updateBar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; self.updateBar.hidden = YES;
    NSBox *backdrop = [[NSBox alloc] initWithFrame:self.updateBar.bounds];
    backdrop.boxType = NSBoxCustom; backdrop.fillColor = [NSColor colorWithCalibratedRed:1 green:0.965 blue:0.8 alpha:1];
    backdrop.borderColor = [NSColor colorWithCalibratedRed:0.9 green:0.81 blue:0.42 alpha:1]; backdrop.cornerRadius = 4; backdrop.titlePosition = NSNoTitle;
    backdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [self.updateBar addSubview:backdrop];
    CGFloat bw = w - 32;
    self.updateLabel = Label(@"", NSMakeRect(10, 9, bw - 230, 18), 12); self.updateLabel.autoresizingMask = NSViewWidthSizable;
    self.updateLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    NSButton *later = Button(@"나중에", NSMakeRect(bw - 210, 4, 86, 28), self, @selector(dismissUpdate:));
    self.updateButton = Button(@"지금 설치", NSMakeRect(bw - 118, 4, 110, 28), self, @selector(installUpdate:));
    later.autoresizingMask = self.updateButton.autoresizingMask = NSViewMinXMargin;
    [self.updateBar addSubview:self.updateLabel]; [self.updateBar addSubview:later]; [self.updateBar addSubview:self.updateButton];
    [content addSubview:self.updateBar];
    // 원격 지원 줄(표 바로 위, 새 버전 줄보다 위). 지원 중에만 보인다.
    self.supportBar = [[NSView alloc] initWithFrame:NSMakeRect(16, h - 124, w - 32, 36)];
    self.supportBar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; self.supportBar.hidden = YES;
    NSBox *supportBackdrop = [[NSBox alloc] initWithFrame:self.supportBar.bounds];
    supportBackdrop.boxType = NSBoxCustom; supportBackdrop.fillColor = [NSColor colorWithCalibratedRed:1 green:0.93 blue:0.85 alpha:1];
    supportBackdrop.borderColor = [NSColor colorWithCalibratedRed:0.88 green:0.6 blue:0.3 alpha:1]; supportBackdrop.cornerRadius = 4; supportBackdrop.titlePosition = NSNoTitle;
    supportBackdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [self.supportBar addSubview:supportBackdrop];
    self.supportLabel = Label(@"", NSMakeRect(10, 9, bw - 120, 18), 12); self.supportLabel.autoresizingMask = NSViewWidthSizable;
    self.supportLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    NSButton *endSupport = Button(@"끝내기", NSMakeRect(bw - 102, 4, 94, 28), self, @selector(endSupportNow:)); endSupport.autoresizingMask = NSViewMinXMargin;
    [self.supportBar addSubview:self.supportLabel]; [self.supportBar addSubview:endSupport];
    [content addSubview:self.supportBar];
}
// 표 위의 줄(원격 지원·새 버전)을 위에서부터 쌓고, 표 높이를 그만큼 줄인다.
- (void)layoutBars {
    if (!self.supportBar || !self.updateBar) return;
    CGFloat top = NSHeight(self.window.contentView.bounds) - 88;
    for (NSView *bar in @[self.supportBar, self.updateBar]) {
        if (bar.hidden) continue;
        NSRect frame = bar.frame; frame.origin.y = top - 36; bar.frame = frame; top -= 40;
    }
    NSRect frame = self.tableScroll.frame; frame.size.height = MAX(40, top - frame.origin.y); self.tableScroll.frame = frame;
}
#pragma mark - 업데이트

// 시작 때·상주 확인 때(6시간에 한 번)·메뉴에서 버전만 묻는다. 설치는 [지금 설치]로만.
- (void)checkUpdate:(BOOL)force {
    if (!force && self.lastUpdateCheck && -self.lastUpdateCheck.timeIntervalSinceNow < 6 * 3600) return;
    self.lastUpdateCheck = NSDate.date;
    YB2Server *server = self.server;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *release = nil; NSException *error = nil;
        @try { release = [YB2Update latest:server]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) { if (force) [self alert:@"업데이트 확인 실패" text:error.reason]; return; }
            self.pendingRelease = [release[@"build"] integerValue] > [YB2Update currentBuild] ? release : nil;
            if (force && !self.pendingRelease) [self alert:@"최신 버전입니다" text:[NSString stringWithFormat:@"지금 빌드 %ld", (long)[YB2Update currentBuild]]];
            if (force) self.dismissedBuild = 0;
            [self refreshUpdateBar]; [self scheduleStatus];
        });
    });
}
- (void)checkUpdateNow:(id)sender { [self checkUpdate:YES]; }
- (void)refreshUpdateBar {
    BOOL show = self.pendingRelease && [self.pendingRelease[@"build"] integerValue] != self.dismissedBuild;
    if (show != !self.updateBar.hidden) { self.updateBar.hidden = !show; [self layoutBars]; }
    NSString *notes = [self.pendingRelease[@"notes"] length] ? [@" · " stringByAppendingString:self.pendingRelease[@"notes"]] : @"";
    self.updateLabel.stringValue = self.pendingRelease ? [NSString stringWithFormat:@"새 버전 있음 · 빌드 %@ (지금 빌드 %ld)%@", self.pendingRelease[@"build"], (long)[YB2Update currentBuild], notes] : @"";
    self.updateLabel.toolTip = self.updateLabel.stringValue;
    NSString *blocked = self.busy ? @"작업 중" : self.checking ? @"전체 확인 중" : nil;
    self.updateButton.enabled = self.pendingRelease && !blocked;
    self.updateButton.toolTip = blocked ? [blocked stringByAppendingString:@" 설치할 수 있습니다."] : nil;
    for (NSMenuItem *item in @[self.statusUpdateItem ?: [NSMenuItem new], self.appUpdateItem ?: [NSMenuItem new]]) {
        item.hidden = !self.pendingRelease;
        item.title = self.pendingRelease ? [NSString stringWithFormat:@"새 버전 설치… (빌드 %@)", self.pendingRelease[@"build"]] : @"";
    }
    [self refreshStatusItem];
}
- (void)dismissUpdate:(id)sender { self.dismissedBuild = [self.pendingRelease[@"build"] integerValue]; [self refreshUpdateBar]; }
- (void)installUpdate:(id)sender {
    NSDictionary *release = self.pendingRelease;
    if (!release) return;
    // 앱 파일만 바꾸고 문서·재생목록은 건드리지 않으므로 PP6가 켜져 있어도 설치한다.
    if (self.busy || self.checking) { [self alert:@"지금은 설치할 수 없습니다" text:@"적용·전체 확인이 끝난 뒤 다시 눌러 주세요."]; return; }
    [self showWindow:nil];
    NSAlert *confirm = [NSAlert new]; confirm.messageText = [NSString stringWithFormat:@"빌드 %@로 바꿀까요?", release[@"build"]];
    confirm.informativeText = @"새 버전을 받아 앱을 바꾸고 다시 켭니다. 지금 앱은 백업 폴더에 남습니다. 영수증·백업·설정은 그대로입니다.";
    [confirm addButtonWithTitle:@"지금 설치"]; [confirm addButtonWithTitle:@"취소"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    NSString *backupRoot = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/YebaeOn Sync 2"] stringByAppendingPathComponent:@"app-backups"];
    YB2Server *server = self.server;
    [self runOrganizer:@"새 버전 설치 중" task:^id{
        return [YB2Update install:release server:server backupRoot:backupRoot progress:^(NSString *message) { dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = message; }); }];
    } done:^(NSString *path) {
        [YB2Update relaunch:path];
        [NSApp terminate:nil];
    }];
}

- (void)openStudio:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:YB2_ORIGIN]]; }
- (void)buildMenu {
    NSMenu *bar = [NSMenu new]; NSMenuItem *appItem = [NSMenuItem new]; [bar addItem:appItem];
    // 프로그램 이름 메뉴: 버전·업데이트·Studio는 메뉴 막대 아이콘 메뉴와 같은 것을 여기에도 둔다(아이콘 메뉴는 창이 닫혀 있을 때 쓴다).
    NSMenu *app = [NSMenu new];
    NSMenuItem *version = [app addItemWithTitle:[NSString stringWithFormat:@"버전: 빌드 %ld", (long)[YB2Update currentBuild]] action:nil keyEquivalent:@""]; version.enabled = NO;
    [app addItemWithTitle:@"업데이트 확인" action:@selector(checkUpdateNow:) keyEquivalent:@""];
    self.appUpdateItem = [app addItemWithTitle:@"새 버전 설치…" action:@selector(installUpdate:) keyEquivalent:@""]; self.appUpdateItem.hidden = !self.pendingRelease;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"예배온 Studio 열기" action:@selector(openStudio:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"로그아웃" action:@selector(logout:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"예배온 Sync 2 종료" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = app;
    NSMenuItem *toolsItem = [NSMenuItem new]; [bar addItem:toolsItem];
    NSMenu *tools = [NSMenu new]; tools.title = @"도구";
    [tools addItemWithTitle:@"다시 비교" action:@selector(compareNow:) keyEquivalent:@"r"];
    [tools addItemWithTitle:@"정리…" action:@selector(showOrganizer:) keyEquivalent:@"o"];
    [tools addItemWithTitle:@"백업 폴더 열기" action:@selector(openBackups:) keyEquivalent:@""];
    [tools addItemWithTitle:@"마지막 적용 되돌리기…" action:@selector(undoLastApply:) keyEquivalent:@""];
    [tools addItem:NSMenuItem.separatorItem];
    [tools addItemWithTitle:@"원격 지원 시작…" action:@selector(toggleSupport:) keyEquivalent:@""];
    [tools addItem:NSMenuItem.separatorItem];
    [tools addItemWithTitle:@"상주 확인 (15분마다)" action:@selector(toggleResident:) keyEquivalent:@""];
    [tools addItemWithTitle:@"로그인 시 실행" action:@selector(toggleLoginItem:) keyEquivalent:@""];
    toolsItem.submenu = tools;
    NSApp.mainMenu = bar;
}

#pragma mark - 입장

- (BOOL)loginSheet {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"예배온 입장"; alert.informativeText = @"공용 비밀번호와 이 Mac의 이름(예: 교회 Mac)을 넣어 주세요. 이 이름이 서버에 저장자로 남습니다.";
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 56)];
    NSTextField *name = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 30, 300, 24)]; name.placeholderString = @"이 Mac의 이름";
    NSSecureTextField *password = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)]; password.placeholderString = @"공용 비밀번호";
    [box addSubview:name]; [box addSubview:password]; alert.accessoryView = box;
    [alert addButtonWithTitle:@"입장"]; [alert addButtonWithTitle:@"취소"];
    alert.window.initialFirstResponder = name;
    if ([alert runModal] != NSAlertFirstButtonReturn) return NO;
    @try {
        [self.server forgetDeviceToken];
        [self.server login:name.stringValue password:password.stringValue];
        @try { [self.server saveSession]; } @catch (NSException *e) { NSLog(@"%@", e.reason); }
        // 상주용 장치 열쇠를 받는다. 서버가 아직 열쇠를 모르면(배포 전) 쿠키로 계속 쓴다.
        @try { [self.server registerDevice:name.stringValue]; [self.server saveDeviceToken]; }
        @catch (NSException *e) { NSLog(@"device key: %@", e.reason); self.server.deviceToken = nil; }
        self.connectionLabel.stringValue = [NSString stringWithFormat:@"%@ 연결됨%@ · %@", name.stringValue, self.server.deviceToken ? @" (장치 열쇠)" : @"", YB2_ORIGIN];
        return YES;
    } @catch (NSException *e) {
        [self alert:@"입장 실패" text:e.reason]; return NO;
    }
}
- (void)logout:(id)sender {
    [self endSupport:@"로그아웃" notifyServer:YES];
    NSString *token = self.server.deviceToken; self.server.deviceToken = nil;
    @try { [self.server request:@"/api/session" method:@"DELETE" body:nil headers:nil]; } @catch (NSException *e) {}
    @try { [self.server forgetSession]; } @catch (NSException *e) {}
    if (token) [self.server forgetDeviceToken];   // 서버의 장치 등록 해제는 웹(Studio)에서 한다
    self.connectionLabel.stringValue = @"로그아웃됨";
    if ([self loginSheet]) [self compareNow:nil];
}
// 401: 장치 열쇠가 해제됐거나 쿠키가 만료됐다. 열쇠를 지우고 다시 입장한다.
- (void)handleLoginRequired {
    if (self.server.deviceToken) [self.server forgetDeviceToken];
    if ([self loginSheet]) [self compareNow:nil];
}
- (void)alert:(NSString *)title text:(NSString *)text {
    NSAlert *alert = [NSAlert new]; alert.messageText = title; alert.informativeText = text ?: @""; [alert runModal];
}

#pragma mark - 시작

- (void)applicationDidFinishLaunching:(NSNotification *)note {
#ifndef YB2_MANUAL_CAPTURE
    [self repairLoginAgent];
#endif
    self.work = dispatch_queue_create("org.yebaeon.sync2", DISPATCH_QUEUE_SERIAL);
    self.rows = [NSMutableArray array]; self.reservations = [NSMutableArray array];
    NSDictionary *savedQuit = [NSUserDefaults.standardUserDefaults dictionaryForKey:kQuitApplyKey];
    if ([savedQuit[@"keys"] isKindOfClass:NSArray.class]) {
        self.quitKeys = savedQuit[@"keys"]; self.quitForced = [savedQuit[@"forced"] isKindOfClass:NSArray.class] ? savedQuit[@"forced"] : @[];
        self.quitConflict = [savedQuit[@"conflict"] isKindOfClass:NSDictionary.class] ? savedQuit[@"conflict"] : nil;
    }
    [self buildMenu]; [self buildWindow]; [self buildStatusItem];
    [self.window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
#ifdef YB2_MANUAL_CAPTURE
    self.server = [[YB2Server alloc] initWithOrigin:YB2_ORIGIN allowLocalTestServer:YES];
    [self.server login:Env(@"YB2_CAPTURE_NAME") password:Env(@"YB2_CAPTURE_PASSWORD")];
#else
    self.server = [[YB2Server alloc] initWithOrigin:YB2_ORIGIN allowLocalTestServer:NO];
    @try { [self.server loadDeviceToken]; } @catch (NSException *e) { NSLog(@"%@", e.reason); }
    @try { [self.server loadSession]; } @catch (NSException *e) { NSLog(@"%@", e.reason); }
#endif
    [self rebuildEngine];
    [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(refreshPresenterState) userInfo:nil repeats:YES];
    [NSTimer scheduledTimerWithTimeInterval:kResidentInterval target:self selector:@selector(residentTick) userInfo:nil repeats:YES];
    self.prefetchProgress = [NSMutableDictionary dictionary];
    [NSTimer scheduledTimerWithTimeInterval:20 target:self selector:@selector(prefetchTick) userInfo:nil repeats:YES];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(applicationTerminated:) name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(didWake:) name:NSWorkspaceDidWakeNotification object:nil];
    [self refreshPresenterState];
    @try {
        if ([self.engine interruptedApplyWaitsForPresenter]) [self alert:@"중단된 적용이 있습니다" text:@"지난번에 파일을 옮기다 멈춘 적용이 있습니다. PP6를 닫으면 다음 비교 때 마무리합니다."];
        else { NSString *finished = [self.engine finishInterruptedApply]; if (finished) [self alert:@"중단된 적용 마무리" text:finished]; }
    } @catch (NSException *e) { [self alert:@"중단된 적용을 마무리하지 못함" text:e.reason]; }
    if (!self.server.cookie && !self.server.deviceToken) { if (![self loginSheet]) return; }
    else self.connectionLabel.stringValue = [NSString stringWithFormat:@"연결 확인 중%@ · %@", self.server.deviceToken ? @" (장치 열쇠)" : @"", YB2_ORIGIN];
    // 켜자마자 서버에 연결한다. 네트워크 오류면 startupCompare가 15초마다 다시 시도한다.
    [self performSelector:@selector(startupCompare) withObject:nil afterDelay:0];
}
- (void)startupCompare {
    if (self.busy) return;
    [self runCycleForce:YES upload:NO completion:^(NSException *error) {
#ifdef YB2_MANUAL_CAPTURE
        if (!error) { dispatch_async(dispatch_get_main_queue(), ^{ [self captureForManual]; }); return; }
        NSLog(@"capture compare failed: %@", error.reason); exit(3);
#endif
        if (!error) {
            // PP6를 닫지 않고 Mac을 꺼서 지난번 종료 뒤 올리기·예약한 적용을 못 했다: 지금 PP6가 꺼져 있으면 이어서 한다.
            BOOL missed = [NSUserDefaults.standardUserDefaults boolForKey:kQuitPendingKey] && self.resident;
            if ((missed || self.quitKeys) && !YBPresenterRunning()) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self note:@"지난번 PP6 종료 뒤 할 일을 이어서 함(PP6를 닫지 않고 Mac을 끈 것으로 봄)"];
                    self.statusLabel.stringValue = @"지난번 PP6 종료 뒤 할 일 이어서 하는 중";
                    [self performSelector:@selector(afterPresenterQuit) withObject:nil afterDelay:1];
                });
                return;
            }
            [self runFullCheckIfDue]; [self checkUpdate:NO]; return;
        }
        if ([error.reason hasPrefix:@"HTTP 401"]) { dispatch_async(dispatch_get_main_queue(), ^{ [self handleLoginRequired]; }); return; }
        if ([error.reason hasPrefix:@"HTTP "]) { dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = error.reason; }); return; }
        // 서버에 닿지 못한 것만 기다렸다 다시 한다. Mac 파일·폴더 문제는 기다려도 그대로이므로 바로 알린다.
        if (!YBIsNetworkFailure(error)) { dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = error.reason ?: @"비교하지 못했습니다."; [self alert:@"비교하지 못함" text:error.reason]; }); return; }
        // 켜자마자 연결하고, 네트워크가 없으면 15초마다 다시 시도한다(최대 5분).
        NSArray *delays = [@"15 15 15 15 15 15 15 15 15 15 15 15 15 15 15 15 15 15 15 15" componentsSeparatedByString:@" "];
        if (self.startupAttempt >= delays.count) { dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = [@"서버에 연결하지 못했습니다. 인터넷 연결 뒤 ‘다시 비교’를 눌러 주세요. " stringByAppendingString:error.reason]; }); return; }
        NSTimeInterval delay = [delays[self.startupAttempt++] doubleValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.statusLabel.stringValue = [NSString stringWithFormat:@"네트워크를 기다리는 중 · %.0f초 뒤 다시 시도", delay];
            [self performSelector:@selector(startupCompare) withObject:nil afterDelay:delay];
        });
    }];
}

#ifdef YB2_MANUAL_CAPTURE
// 고를 줄(YB2_CAPTURE_SELECT)을 고르고, 제목 줄까지 포함한 창을 2배 해상도 PNG(YB2_CAPTURE_OUT)로 저장한다.
- (void)captureForManual {
    NSString *select = Env(@"YB2_CAPTURE_SELECT");
    for (NSUInteger i = 0; i < self.rows.count; i++) if ([self.rows[i][@"name"] isEqual:select]) [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    // 그림에는 로컬 시험 주소·임시 폴더 대신 교회 Mac에서 보이는 주소와 기본 폴더를 보인다.
    self.connectionLabel.stringValue = [NSString stringWithFormat:@"연결됨 (장치 열쇠) · %@", kOrigin];
    self.rootLabel.stringValue = @"문서 폴더  /Users/church/Documents/ProPresenter6";
    self.playlistLabel.stringValue = @"재생목록  /Users/church/Library/Application Support/RenewedVision/ProPresenter6/Playlists/기본 .pro6pl";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSView *frame = self.window.contentView.superview;
        NSSize size = frame.bounds.size;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)size.width * 2 pixelsHigh:(NSInteger)size.height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = size;
        [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:rep];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        BOOL ok = [png writeToFile:Env(@"YB2_CAPTURE_OUT") atomically:YES];
        NSLog(@"capture %@ %@", Env(@"YB2_CAPTURE_OUT"), ok ? @"saved" : @"failed");
        exit(ok ? 0 : 4);
    });
}
#endif

#pragma mark - 상주

static BOOL IsPresenter(NSRunningApplication *app) {
    return [app.localizedName.lowercaseString hasPrefix:@"propresenter"] || [app.bundleIdentifier.lowercaseString containsString:@"propresenter"];
}
- (void)residentTick {
    [self checkUpdate:NO];
    if (!self.resident || self.busy) return;
    [self runCycleForce:NO upload:NO completion:^(NSException *error) {
        if ([error.reason hasPrefix:@"HTTP 401"]) dispatch_async(dispatch_get_main_queue(), ^{ [self handleLoginRequired]; });
    }];
}
// 예배가 끝나 PP6를 닫았다: (상주 중이면) Mac에서 고친 것과 새 문서·새 예배를 올린다. 받을 것은 창에 보여 주기만 하고,
// [PP6 닫으면 적용]을 예약했으면 그 비교 뒤에 예약한 줄을 적용한다. PP6가 파일을 마저 쓰도록 잠시 기다린다.
- (void)applicationTerminated:(NSNotification *)note {
    if (!IsPresenter(note.userInfo[NSWorkspaceApplicationKey]) || (!self.resident && !self.quitKeys)) return;
    self.statusLabel.stringValue = self.quitKeys ? @"PP6 종료 확인 · 잠시 뒤 예약한 적용" : @"PP6 종료 확인 · 잠시 뒤 올리기";
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(afterPresenterQuit) object:nil];
    [self performSelector:@selector(afterPresenterQuit) withObject:nil afterDelay:10];
}
- (void)afterPresenterQuit {
    if (self.busy) { [self performSelector:@selector(afterPresenterQuit) withObject:nil afterDelay:30]; return; }
    if (YBPresenterRunning()) return;   // 그 사이 다시 켰다: 다음 종료 때
    [self runCycleForce:YES upload:self.resident completion:^(NSException *error) {
        if (!error) [NSUserDefaults.standardUserDefaults setBool:NO forKey:kQuitPendingKey];
        if (!self.quitKeys) return;
        if (error && YBIsNetworkFailure(error)) { [self performSelector:@selector(afterPresenterQuit) withObject:nil afterDelay:60]; return; }   // 서버에 닿지 못했다: 1분 뒤 다시
        // 그 밖의 실패는 다시 해도 같다. 예약은 남겨 두고 알린다. 다음에 켤 때나 PP6를 다시 닫을 때 이어서 한다.
        if (error) { [self alert:@"예약한 적용을 하지 못함" text:[@"비교하지 못했습니다. 예약은 남겨 두었습니다.\n" stringByAppendingString:error.reason ?: @""]]; return; }
        [self runQuitApply];
    }];
}
- (void)didWake:(NSNotification *)note {
    if (!self.resident) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(residentTick) object:nil];
    [self performSelector:@selector(residentTick) withObject:nil afterDelay:30];   // 깬 직후에는 네트워크가 없다
}

#pragma mark - 비교·올리기·적용

// [적용]으로 고를 수 있는 줄. Mac 파일을 바꾸는 줄(받기·빼기·문서 정리)은 PP6가 꺼져 있어야 한다.
static BOOL Checkable(NSDictionary *row) { return [@[@"receive", @"mac", @"trash", @"actions", @"macNew"] containsObject:row[@"status"] ?: @""]; }
// 받을 것이 "이력 없음" 문서뿐인 줄: [적용]으로는 아무것도 바뀌지 않는다(Mac 파일을 지키고 정리 창으로 보낸다). 체크를 꺼 두고 정리 창으로 안내한다.
static BOOL NoHistoryOnly(NSDictionary *row) {
    if (![row[@"status"] isEqual:@"receive"] || [row[@"orderChanged"] boolValue] || [row[@"macDeleted"] boolValue] || [row[@"serverNew"] boolValue]) return NO;
    if ([row[@"images"] count] || [row[@"macOnlyDocuments"] count] || [row[@"macNewDocuments"] count] || [row[@"revertedOrder"] boolValue] || [row[@"revertedDocuments"] count]) return NO;
    NSUInteger unknown = 0;
    for (NSString *path in row[@"macChangedDocuments"]) if ([row[@"macChangedReasons"][path] isEqual:@"technical"]) unknown++;
    return unknown > 0 && unknown == [row[@"documents"] count];
}
static BOOL ChangesMac(NSDictionary *row) { return [@[@"receive", @"trash", @"actions"] containsObject:row[@"status"] ?: @""] || [row[@"images"] count]; }
static NSArray *RowDocumentPaths(NSDictionary *row);
static NSString *Names(NSArray *paths);
// 예약한 강제 동작 중 Mac 파일을 바꾸는 것: 서버 순서로 덮어쓰기, 서버 것 받기, Mac에서 지우기
static BOOL ForceChangesMac(NSDictionary *item) { return [item[@"kind"] isEqual:@"order"] ? [item[@"fromServer"] boolValue] : [@[@"server", @"trashMac"] containsObject:item[@"action"] ?: @""]; }

- (void)setBusy:(BOOL)busy {
    _busy = busy;
    self.compareButton.enabled = !busy;
    [self.table reloadData];
    [self refreshApplyButton];
    [self refreshStatusItem];
    if (self.organizer) [self refreshOrganizerButtons];
    if (self.updateBar) [self refreshUpdateBar];
    if (!busy) [self scheduleStatus];
}
- (void)refreshPresenterState {
    BOOL running = YBPresenterRunning();
    self.presenterLabel.stringValue = running ? @"PP6 실행 중" : @"PP6 꺼져 있음";
    if (running && ![NSUserDefaults.standardUserDefaults boolForKey:kQuitPendingKey]) [NSUserDefaults.standardUserDefaults setBool:YES forKey:kQuitPendingKey];
    if (self.presenterSeen && self.presenterSeen.boolValue != running) [self scheduleStatus];
    self.presenterSeen = @(running);
    [self refreshApplyButton];
    if (self.pendingRelease) [self refreshUpdateBar];
}
// 고른 줄과 예약한 강제 동작 수. 올리기만이면 PP6가 켜져 있어도 되고, Mac 파일을 바꾸는 것이 하나라도 있으면 PP6를 닫아야 한다.
// PP6가 켜져 있고 Mac 파일을 바꾸는 것이 있으면 [PP6 닫으면 적용]: 지금은 Mac에 없던 문서·그림만 넣고 나머지는 PP6를 닫을 때 적용한다.
- (void)refreshApplyButton {
    if (self.quitKeys) { self.applyButton.enabled = !self.busy; self.applyButton.title = @"적용 예약 취소"; return; }
    NSUInteger count = 0; BOOL changesMac = NO;
    for (NSDictionary *row in self.rows) if ([row[@"checked"] boolValue] && !NoHistoryOnly(row)) { count++; changesMac = changesMac || ChangesMac(row); }
    for (NSDictionary *item in self.reservations) { count++; changesMac = changesMac || ForceChangesMac(item); }
    self.applyButton.enabled = !self.busy && count > 0;
    self.applyButton.title = !count ? @"적용" : changesMac && YBPresenterRunning() ? [NSString stringWithFormat:@"PP6 닫으면 적용 (%lu)", (unsigned long)count] : [NSString stringWithFormat:@"%lu개 적용", (unsigned long)count];
}
- (void)refreshStatusItem {
    NSUInteger waiting = 0, hold = 0;
    for (NSDictionary *row in self.rows) { if ([row[@"bulk"] boolValue]) continue; if (Checkable(row) && !([row[@"macDeleted"] boolValue]) && !NoHistoryOnly(row)) waiting++; else if ([row[@"status"] isEqual:@"hold"] || NoHistoryOnly(row)) hold++; }
    NSString *title = self.busy ? @"예배온 확인 중" : self.quitKeys ? [@"예배온 · " stringByAppendingString:[self prefetchLine] ?: @"PP6 닫으면 적용"] : waiting ? [NSString stringWithFormat:@"예배온 대기 %lu", (unsigned long)waiting] : hold ? [NSString stringWithFormat:@"예배온 보류 %lu", (unsigned long)hold] : @"예배온 최신";
    if (self.supportUntil) title = [@"원격 지원 · " stringByAppendingString:title];
    self.statusItem.button.title = self.pendingRelease ? [title stringByAppendingString:@" · 새 버전"] : title;
    NSString *state = self.busy ? @"확인 중" : waiting ? [NSString stringWithFormat:@"적용할 것 %lu", (unsigned long)waiting] : hold ? [NSString stringWithFormat:@"보류 %lu", (unsigned long)hold] : @"모두 같음";
    NSString *at = self.lastCycleAt ? [@" · " stringByAppendingString:[NSDateFormatter localizedStringFromDate:self.lastCycleAt dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]] : @"";
    self.statusLineItem.title = [state stringByAppendingString:at];
}
- (void)showRows:(NSArray *)result {
    [self.rows removeAllObjects];
    // Mac에서 지운 예배는 기본 체크 꺼짐(되살리지 않는다). 나머지 고를 수 있는 줄은 켜 둔다.
    // 서버 휴지통 정리(bulk)도 기본 체크 꺼짐: 수천 개일 수 있어 급한 받기와 묶지 않는다. 시간 날 때 체크해 적용한다.
    for (NSDictionary *row in result) { NSMutableDictionary *m = [row mutableCopy]; m[@"checked"] = @(Checkable(row) && ![row[@"macDeleted"] boolValue] && !NoHistoryOnly(row) && ![row[@"bulk"] boolValue]); [self.rows addObject:m]; }
    self.prefetchHalted = NO;
    [self markPrefetch];
    [self.table reloadData];
    NSUInteger receive = 0, mac = 0, hold = 0, trash = 0, cleanup = 0, batches = 0;
    for (NSDictionary *row in self.rows) {
        NSString *status = row[@"status"];
        if (row[@"batch"]) { if ([status isEqual:@"receive"]) batches++; else if ([status isEqual:@"hold"]) hold++; }
        else if ([row[@"bulk"] boolValue]) cleanup += [row[@"trashes"] count] + [row[@"imageTrashes"] count];
        else if (NoHistoryOnly(row)) hold++;
        else if ([status isEqual:@"receive"] && ![row[@"macDeleted"] boolValue]) receive++;
        else if ([status isEqual:@"mac"] || [status isEqual:@"macNew"]) mac++;
        else if ([status isEqual:@"trash"]) trash++;
        else if ([status isEqual:@"actions"]) trash += [row[@"renames"] count] + [row[@"trashes"] count] + [row[@"imageTrashes"] count];
        else if ([status isEqual:@"hold"]) hold++;
    }
    NSMutableArray *parts = [NSMutableArray array];
    if (receive) [parts addObject:[NSString stringWithFormat:@"받을 예배 %lu개", (unsigned long)receive]];
    if (mac) [parts addObject:[NSString stringWithFormat:@"올릴 예배 %lu개", (unsigned long)mac]];
    if (trash) [parts addObject:[NSString stringWithFormat:@"서버 정리 %lu개", (unsigned long)trash]];
    if (hold) [parts addObject:[NSString stringWithFormat:@"정리 창에서 정할 것 %lu개", (unsigned long)hold]];
    if (batches) [parts addObject:[NSString stringWithFormat:@"일괄 작업 %lu개(시간 날 때 체크)", (unsigned long)batches]];
    if (cleanup) [parts addObject:[NSString stringWithFormat:@"휴지통 정리 %lu개(시간 날 때 체크)", (unsigned long)cleanup]];
    self.statusLabel.stringValue = parts.count ? [parts componentsJoinedByString:@" · "] : @"모두 같음";
    self.summary = self.statusLabel.stringValue;
    if (self.reservations.count) self.statusLabel.stringValue = [NSString stringWithFormat:@"%@ · 강제 동작 예약 %lu개", self.summary, (unsigned long)self.reservations.count];
    if (self.quitKeys) self.statusLabel.stringValue = [NSString stringWithFormat:@"%@ · PP6를 닫으면 적용(예배 %lu개%@)", self.summary, (unsigned long)self.quitKeys.count, self.quitForced.count ? [NSString stringWithFormat:@", 강제 동작 %lu개", (unsigned long)self.quitForced.count] : @""];
    self.connectionLabel.stringValue = [NSString stringWithFormat:@"연결됨%@ · %@", self.server.deviceToken ? @" (장치 열쇠)" : @"", YB2_ORIGIN];
    [self refreshApplyButton]; [self refreshStatusItem]; [self refreshReview];
}
static NSString *Summary(NSDictionary *result) {
    NSMutableString *text = [NSMutableString string];
    NSDictionary *upload = result[@"upload"], *apply = result[@"apply"], *created = result[@"created"], *forced = result[@"forced"];
    if ([forced[@"done"] count]) [text appendFormat:@"강제 동작: %@\n", [forced[@"done"] componentsJoinedByString:@", "]];
    for (NSString *label in forced[@"failed"]) [text appendFormat:@"강제 동작 실패 · %@: %@\n", label, forced[@"failed"][label]];
    NSDictionary *chosen = result[@"chosen"];
    if ([chosen[@"mac"] count]) [text appendFormat:@"Mac 것 올림(양쪽 수정): %@\n", [chosen[@"mac"] componentsJoinedByString:@", "]];
    for (NSString *path in chosen[@"macFailed"]) [text appendFormat:@"Mac 것 올리기 실패(Mac 파일은 그대로) · %@: %@\n", path, chosen[@"macFailed"][path]];
    if ([chosen[@"skipped"] count]) [text appendFormat:@"이번에 건너뜀(양쪽 수정, 다음 [적용] 때 다시 물음): %@\n", [chosen[@"skipped"] componentsJoinedByString:@", "]];
    if ([result[@"deferred"] count]) [text appendFormat:@"강제 동작과 겹쳐 이번에 하지 않음(다시 비교한 뒤 남은 것만 보임): %@\n", [result[@"deferred"] componentsJoinedByString:@", "]];
    if ([created[@"created"] count]) [text appendFormat:@"새 문서 올림: %@\n", [created[@"created"] componentsJoinedByString:@", "]];
    if ([created[@"renamed"] count]) { NSMutableArray *names = [NSMutableArray array]; for (NSDictionary *item in created[@"renamed"]) [names addObject:[NSString stringWithFormat:@"%@ → %@", [item[@"from"] stringByDeletingPathExtension], [item[@"to"] stringByDeletingPathExtension]]]; [text appendFormat:@"Mac에서 바꾼 이름 서버에 반영: %@\n", [names componentsJoinedByString:@", "]]; }
    if ([created[@"media"] integerValue]) [text appendFormat:@"새 이미지 올림: %@개\n", created[@"media"]];
    if ([created[@"collisions"] count]) [text appendFormat:@"서버에 같은 이름이 있어 올리지 않음(정리 창): %@\n", [created[@"collisions"] componentsJoinedByString:@", "]];
    for (NSString *name in created[@"failed"]) [text appendFormat:@"새 문서 올리기 실패 · %@: %@\n", name, created[@"failed"][name]];
    if ([upload[@"uploaded"] count]) [text appendFormat:@"올림: %@\n", [upload[@"uploaded"] componentsJoinedByString:@", "]];
    if ([upload[@"usage"] integerValue]) [text appendFormat:@"사용일 보고: 문서 %@개\n", upload[@"usage"]];
    for (NSString *name in upload[@"failed"]) [text appendFormat:@"올리기 실패 · %@: %@\n", name, upload[@"failed"][name]];
    if ([apply[@"applied"] count]) [text appendFormat:@"적용함: %@\n", [apply[@"applied"] componentsJoinedByString:@", "]];
    if ([apply[@"fromWaiting"] integerValue]) [text appendFormat:@"미리 받아 둔 문서 %@개로 적용함\n", apply[@"fromWaiting"]];
    if ([apply[@"images"] integerValue]) [text appendFormat:@"이미지 받음: %@개\n", apply[@"images"]];
    for (NSString *line in apply[@"imageFailed"]) [text appendFormat:@"이미지 받기 실패(문서는 적용함) · %@\n", line];
    for (NSString *name in apply[@"failed"]) [text appendFormat:@"적용 실패 · %@: %@\n", name, apply[@"failed"][name]];
    NSArray *overwritten = apply[@"overwritten"];
    if (overwritten.count) {
        NSArray *shown = [overwritten subarrayWithRange:NSMakeRange(0, MIN(30, overwritten.count))];
        [text appendFormat:@"일괄 작업으로 덮은 Mac 문서 %lu개(Mac 것은 백업 폴더에): %@%@\n", (unsigned long)overwritten.count, Names(shown), overwritten.count > shown.count ? [NSString stringWithFormat:@" 외 %lu개", (unsigned long)(overwritten.count - shown.count)] : @""];
    }
    if ([apply[@"held"] count]) [text appendFormat:@"이력 없는 다른 내용이라 Mac 파일을 그대로 둠(정리 창에서 고르기): %@\n", [apply[@"held"] componentsJoinedByString:@", "]];
    if ([apply[@"revisions"] integerValue]) [text appendFormat:@"Mac 수정본 %@개는 서버에 보관했습니다(웹에서 비교).\n", apply[@"revisions"]];
    for (NSString *line in apply[@"revisionFailed"]) [text appendFormat:@"보관본 올리기 실패(Mac 백업에는 있음) · %@\n", line];
    if ([apply[@"backup"] length]) [text appendFormat:@"\n바꾸기 전 파일은 백업 폴더에 있습니다.\n%@", apply[@"backup"]];
    return text;
}
// 한 회차: (강제가 아니면) 변경 일지 확인 → 비교 → (PP6 종료 뒤면) 올리기 → 다시 비교 → 일지 번호·적용 보고. 적용은 하지 않는다.
- (void)runCycleForce:(BOOL)force upload:(BOOL)upload completion:(void (^)(NSException *error))completion {
    if (self.busy) return;
    self.busy = YES; self.statusLabel.stringValue = force ? @"비교 중" : @"서버 변경 확인 중";
    dispatch_async(self.work, ^{
        NSArray *rows = nil; NSDictionary *synced = nil; NSException *error = nil; NSNumber *head = nil; BOOL compared = NO;
        @try {
            BOOL relevant = force;
            @try { NSDictionary *check = [self.engine checkChanges]; head = check[@"head"]; relevant = relevant || [check[@"relevant"] boolValue]; }
            @catch (NSException *e) {
                if ([e.reason hasPrefix:@"HTTP 401"] || ![e.reason hasPrefix:@"HTTP "]) @throw;   // 입장 필요·네트워크 없음
                // 변경 일지가 없는 서버(2단계 배포 전): 15분마다 전체 비교하지 않고 1시간에 한 번만 한다.
                if (!self.lastFullCompare || -self.lastFullCompare.timeIntervalSinceNow > 3600) relevant = YES;
            }
            if (relevant) {
                rows = [self.engine compare]; compared = YES; self.lastFullCompare = NSDate.date;
                if (upload) {
                    synced = [self.engine syncRows:rows forced:nil automatic:YES];
                    if (synced.count) rows = [self.engine compare];
                }
            }
            if (head) [self.engine markSeen:head];
            if (rows) { @try { [self.engine reportApplied:head rows:rows]; } @catch (NSException *e) { NSLog(@"applied report: %@", e.reason); } }
        } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!error) self.lastCycleAt = NSDate.date;
            self.lastError = error.reason;
            [self takeEngineNotice];
            if (error) [self note:[@"확인 실패 · " stringByAppendingString:error.reason ?: @""]];
            self.busy = NO;
            if (rows) [self showRows:rows];
            else if (error) self.statusLabel.stringValue = error.reason ?: @"확인 실패";
            else if (!compared) { self.statusLabel.stringValue = [@"바뀐 것 없음 · " stringByAppendingString:[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]]; [self refreshStatusItem]; }
            NSString *summary = synced ? Summary(synced) : @"";
            if (summary.length) { self.statusLabel.stringValue = [[summary componentsSeparatedByString:@"\n"].firstObject stringByAppendingString:@" (자동)"]; [self note:[@"자동 올리기 · " stringByAppendingString:summary]]; }
            if (completion) completion(error);
        });
    });
}
- (void)runCompareWithCompletion:(void (^)(NSException *error))completion { [self runCycleForce:YES upload:NO completion:completion]; }
- (void)compareNow:(id)sender {
    if (self.busy) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(startupCompare) object:nil];
    [self runCompareWithCompletion:^(NSException *error) {
        if ([error.reason hasPrefix:@"HTTP 401"]) dispatch_async(dispatch_get_main_queue(), ^{ [self handleLoginRequired]; });
    }];
}
// 예약을 바꾸고 설정에도 남긴다(nil이면 지움). 강제 동작은 설정에 쓸 수 있는 칸만 남긴다(줄은 적용 때 다시 맞춘다).
- (void)storeQuitKeys:(NSArray *)keys forced:(NSArray *)forced { [self storeQuitKeys:keys forced:forced conflict:nil]; }
- (void)storeQuitKeys:(NSArray *)keys forced:(NSArray *)forced conflict:(NSDictionary *)conflict {
    NSMutableArray *plain = [NSMutableArray array];
    for (NSDictionary *item in forced ?: @[]) { NSMutableDictionary *kept = [NSMutableDictionary dictionary]; for (NSString *key in @[@"kind", @"key", @"path", @"action", @"label", @"fromServer"]) if ([item[key] isKindOfClass:NSString.class] || [item[key] isKindOfClass:NSNumber.class]) kept[key] = item[key]; [plain addObject:kept]; }
    self.quitKeys = keys; self.quitForced = keys ? plain : nil; self.quitConflict = keys ? conflict : nil;
    if (!keys) [self.prefetchProgress removeAllObjects];
    NSMutableDictionary *saved = [@{@"keys": keys ?: @[], @"forced": plain} mutableCopy];
    if (conflict) saved[@"conflict"] = conflict;
    if (keys) [NSUserDefaults.standardUserDefaults setObject:saved forKey:kQuitApplyKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:kQuitApplyKey];
}
// 고른 줄에서 양쪽 다 고친 문서(영수증 이후 Mac과 서버가 모두 바뀜). 이력 없는 문서는 정리 창이 맡으므로 넣지 않는다.
// 일괄 작업 묶음 줄은 묻지 않고 서버 것을 놓는다(Mac 것은 백업 폴더).
static NSArray *BothChangedPaths(NSArray *rows) {
    NSMutableOrderedSet *paths = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *row in rows) if (!row[@"batch"]) for (NSString *path in row[@"macChangedDocuments"]) if ([row[@"macChangedReasons"][path] isEqual:@"both-changed"]) [paths addObject:path];
    return paths.array;
}
// 양쪽 다 고친 문서를 한 번에 묻는다. 반환: "server" | "mac" | "skip"
- (NSString *)askBothChanged:(NSArray *)paths later:(BOOL)later {
    NSMutableString *list = [NSMutableString string];
    for (NSUInteger i = 0; i < paths.count && i < 15; i++) [list appendFormat:@"· %@\n", [paths[i] stringByDeletingPathExtension]];
    if (paths.count > 15) [list appendFormat:@"외 %lu개\n", (unsigned long)(paths.count - 15)];
    NSAlert *ask = [NSAlert new];
    ask.messageText = [NSString stringWithFormat:@"Mac과 서버에서 모두 고친 문서 %lu개", (unsigned long)paths.count];
    ask.informativeText = [NSString stringWithFormat:@"지난번 받은 뒤 이 문서들은 이 Mac에서도, 서버에서도 고쳐졌습니다.\n\n%@\n서버 것 받기: Mac 것은 백업 폴더와 서버 보관본에 남깁니다.\nMac 것 올리기: Mac 것을 서버 새 버전으로 올리고 이 Mac 파일은 그대로 둡니다.\n건너뛰기: 이번에는 둘 다 그대로 두고 다음 [적용] 때 다시 묻습니다.%@", list, later ? @"\n\nPP6를 닫으면 고른 대로 합니다." : @""];
    [ask addButtonWithTitle:@"서버 것 받기 (Mac 것은 보관)"]; [ask addButtonWithTitle:@"Mac 것 올리기"]; [ask addButtonWithTitle:@"이 문서들은 이번에 건너뛰기"];
    NSModalResponse answer = [ask runModal];
    return answer == NSAlertFirstButtonReturn ? @"server" : answer == NSAlertSecondButtonReturn ? @"mac" : @"skip";
}
static NSDictionary *ChoicesFor(NSArray *paths, NSString *choice) {
    NSMutableDictionary *choices = [NSMutableDictionary dictionary];
    for (NSString *path in paths) choices[path] = choice;
    return choices;
}
// 줄을 가리키는 이름. 문서 정리 줄처럼 예배 key가 없는 줄은 이름으로.
static NSString *RowID(NSDictionary *row) { return row[@"key"] ?: row[@"name"] ?: @""; }
// [적용]할 줄: keys가 없으면 체크한 줄, 있으면 그 줄(예약). 이력 없는 문서뿐인 줄은 organizerOnly로.
- (NSArray *)rowsToApply:(NSSet *)keys organizerOnly:(NSMutableArray *)organizerOnly {
    NSMutableArray *selected = [NSMutableArray array];
    for (NSDictionary *row in self.rows) if ((keys ? [keys containsObject:RowID(row)] : [row[@"checked"] boolValue]) && Checkable(row)) [NoHistoryOnly(row) ? organizerOnly : selected addObject:row];
    return selected;
}
static NSString *OrganizerNote(NSArray *organizerOnly) {
    return organizerOnly.count ? [NSString stringWithFormat:@"%@: 이력 없는 문서뿐이라 [적용]으로는 바뀌지 않습니다. 정리 창에서 서버 것 받기·Mac 것 올리기로 정해 주세요.", [[organizerOnly valueForKey:@"name"] componentsJoinedByString:@", "]] : nil;
}
// 예약한 강제 동작은 지금 비교 결과의 줄로 다시 맞춘다. 그 사이 사라졌거나 할 수 없게 된 것은 skipped로.
- (NSArray *)resolveForced:(NSArray *)items skipped:(NSMutableArray *)skipped {
    NSMutableArray *forced = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSDictionary *row = nil; for (NSDictionary *each in self.rows) if ([each[@"key"] isEqual:item[@"key"]]) row = each;
        BOOL ok = [item[@"kind"] isEqual:@"order"] ? row != nil : row != nil && [RowDocumentPaths(row) containsObject:item[@"path"]] && [[self forceState:item[@"path"]][item[@"action"]] boolValue];
        if (!ok) { [skipped addObject:item[@"label"]]; continue; }
        NSMutableDictionary *resolved = [item mutableCopy]; if (row) resolved[@"row"] = row; [forced addObject:resolved];
    }
    return forced;
}
- (void)applyNow:(id)sender {
    if (self.busy) return;
    if (self.quitKeys) {
        [self storeQuitKeys:nil forced:nil];
        [self note:@"PP6 닫으면 적용 예약 취소"]; self.statusLabel.stringValue = self.summary ?: @"";
        [self refreshApplyButton]; [self refreshStatusItem];
        return;
    }
    NSMutableArray *organizerOnly = [NSMutableArray array], *skipped = [NSMutableArray array];
    NSArray *selected = [self rowsToApply:nil organizerOnly:organizerOnly], *forced = [self resolveForced:self.reservations skipped:skipped];
    NSString *organizerNote = OrganizerNote(organizerOnly);
    BOOL changesMac = NO;
    for (NSDictionary *row in selected) changesMac = changesMac || ChangesMac(row);
    for (NSDictionary *item in forced) changesMac = changesMac || ForceChangesMac(item);
    BOOL later = changesMac && YBPresenterRunning();
    if (self.reservations.count) {
        NSMutableString *text = [NSMutableString stringWithString:@"권장과 상관없이 실행합니다.\n"];
        for (NSDictionary *item in forced) [text appendFormat:@"\n· %@", item[@"label"]];
        if (skipped.count) [text appendFormat:@"\n\n지금은 할 수 없어 뺌: %@", [skipped componentsJoinedByString:@", "]];
        if (selected.count) [text appendFormat:@"\n\n고른 예배 %lu개도 함께 적용합니다. 강제 동작과 겹치는 예배는 이번에 하지 않습니다.", (unsigned long)selected.count];
        if (later) [text appendString:@"\n\nPP6가 켜져 있어 PP6를 닫으면 실행합니다."];
        NSAlert *confirm = [NSAlert new]; confirm.messageText = [NSString stringWithFormat:@"예약한 강제 동작 %lu개", (unsigned long)forced.count]; confirm.informativeText = text;
        [confirm addButtonWithTitle:later ? @"PP6 닫으면 적용" : @"적용"]; [confirm addButtonWithTitle:@"취소"];
        if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    }
    if (!selected.count && !forced.count) {
        if (organizerNote) {
            NSAlert *alert = [NSAlert new]; alert.messageText = @"정리 창에서 정할 것"; alert.informativeText = organizerNote;
            [alert addButtonWithTitle:@"정리 창 열기"]; [alert addButtonWithTitle:@"닫기"];
            if ([alert runModal] == NSAlertFirstButtonReturn) [self showOrganizer:nil];
        }
        return;
    }
    NSArray *bothChanged = BothChangedPaths(selected);
    NSString *choice = bothChanged.count ? [self askBothChanged:bothChanged later:later] : nil;
    if (later) { [self reserveQuitApply:selected forced:[self.reservations copy] conflict:choice ? @{@"choice": choice, @"paths": bothChanged} : nil]; return; }
    [self.reservations removeAllObjects]; [self refreshReservations];
    [self runApply:selected forced:forced choices:choice ? ChoicesFor(bothChanged, choice) : nil note:organizerNote reserved:NO];
}
// PP6가 켜져 있다: 지금은 Mac에 없던 문서·그림만 넣고(PP6가 열어 둔 파일·재생목록은 건드리지 않음) 나머지는 PP6를 닫으면 적용한다.
- (void)reserveQuitApply:(NSArray *)selected forced:(NSArray *)forced conflict:(NSDictionary *)conflict {
    NSMutableArray *keys = [NSMutableArray array]; for (NSDictionary *row in selected) [keys addObject:RowID(row)];
    [self storeQuitKeys:keys forced:forced conflict:conflict];
    [self.reservations removeAllObjects]; [self refreshReservations];
    self.busy = YES; self.statusLabel.stringValue = @"PP6가 켜져 있어 새 문서·그림만 넣는 중";
    dispatch_async(self.work, ^{
        NSDictionary *placed = nil; NSException *error = nil;
        @try { placed = [self.engine placeNewFiles:selected]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO;
            NSMutableString *text = [NSMutableString string];
            if (error) [text appendFormat:@"새 파일 넣기 실패: %@\n", error.reason ?: @""];
            if ([placed[@"documents"] count]) [text appendFormat:@"새 문서 넣음: %@\n", [placed[@"documents"] componentsJoinedByString:@", "]];
            if ([placed[@"images"] count]) [text appendFormat:@"그림 넣음: %lu개(Finder에서 엽니다)\n", (unsigned long)[placed[@"images"] count]];
            for (NSString *path in placed[@"failed"]) [text appendFormat:@"새 문서 받기 실패 · %@: %@\n", path, placed[@"failed"][path]];
            for (NSString *line in placed[@"imageFailed"]) [text appendFormat:@"그림 받기 실패 · %@\n", line];
            if (!text.length) [text appendString:@"지금 넣을 새 문서·그림은 없었습니다.\n"];
            [text appendFormat:@"\n나머지(예배 %lu개%@)는 PP6를 닫으면 적용합니다. 예배 중에는 그대로 두세요. PP6를 닫지 않고 Mac을 꺼도 다음에 켤 때 PP6가 꺼져 있으면 이어서 합니다. 취소하려면 [적용 예약 취소]를 누르세요.", (unsigned long)self.quitKeys.count, self.quitForced.count ? [NSString stringWithFormat:@", 강제 동작 %lu개", (unsigned long)self.quitForced.count] : @""];
            [self note:[@"PP6 닫으면 적용 예약 · " stringByAppendingString:text]];
            [self alert:@"PP6를 닫으면 적용" text:text];
            [self revealImages:placed[@"images"]];
            [self compareNow:nil];
        });
    });
}
// 적용 예약한 일괄 작업 묶음 줄(PP6가 켜져 있는 동안만 미리 받는다)
- (NSArray *)prefetchRows {
    if (!self.quitKeys || !YBPresenterRunning()) return @[];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in self.rows) if (row[@"batch"] && [row[@"status"] isEqual:@"receive"] && [self.quitKeys containsObject:RowID(row)]) [rows addObject:row];
    return rows;
}
// 줄마다 미리 받은 정도를 붙인다(예약하지 않은 줄은 뗀다). 적용·비교 중에는 그 작업이 줄을 읽으므로 건드리지 않는다.
- (void)markPrefetch {
    if (self.busy) return;
    NSArray *rows = [self prefetchRows];
    for (NSMutableDictionary *row in self.rows) { if ([rows indexOfObjectIdenticalTo:row] != NSNotFound && self.prefetchProgress[row[@"key"]]) row[@"prefetch"] = self.prefetchProgress[row[@"key"]]; else [row removeObjectForKey:@"prefetch"]; }
    [self.table reloadData];
    [self refreshStatusItem];
}
// 메뉴 막대에 보일 미리 받기 한 줄. 받는 중일 때만.
- (NSString *)prefetchLine {
    NSUInteger total = 0, ready = 0;
    for (NSDictionary *row in self.rows) { NSDictionary *prefetch = row[@"prefetch"]; total += [prefetch[@"total"] unsignedIntegerValue]; ready += [prefetch[@"ready"] unsignedIntegerValue]; }
    return total && ready < total ? [NSString stringWithFormat:@"미리 받는 중 %lu/%lu", (unsigned long)ready, (unsigned long)total] : nil;
}
// 25개씩 받는다. 다 받을 것이 남았으면 바로 다음 묶음을 잇고, 사이사이 비교·적용이 끼어들 수 있다.
- (void)prefetchTick {
    if (self.prefetching || self.busy || self.prefetchHalted || (self.prefetchRetryAt && self.prefetchRetryAt.timeIntervalSinceNow > 0)) return;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in [self prefetchRows]) [rows addObject:[row copy]];   // 화면 줄은 main에서 바뀌므로 사본을 넘긴다
    if (!rows.count) return;
    self.prefetching = YES;
    dispatch_async(self.work, ^{
        NSDictionary *result = nil; NSException *error = nil;
        @try { result = [self.engine prefetchRows:rows limit:25]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.prefetching = NO;
            if (error) {
                self.prefetchRetryAt = [NSDate dateWithTimeIntervalSinceNow:60];
                if (!YBIsNetworkFailure(error)) [self note:[@"일괄 작업 미리 받기 멈춤 · " stringByAppendingString:error.reason ?: @""]];
                return;
            }
            self.prefetchRetryAt = nil;
            BOOL wasLoading = [self prefetchLine] != nil || !self.prefetchProgress.count;
            [self.prefetchProgress addEntriesFromDictionary:result[@"rows"]];
            [self markPrefetch];
            NSString *stopped = result[@"stopped"];
            NSUInteger downloaded = [result[@"downloaded"] unsignedIntegerValue];
            if (stopped.length) { self.prefetchHalted = YES; [self note:[@"일괄 작업 미리 받기 · " stringByAppendingString:stopped]]; self.statusLabel.stringValue = stopped; return; }
            if (wasLoading && ![self prefetchLine]) [self note:@"일괄 작업 미리 받기 끝 · PP6를 닫으면 적용"];
            if (downloaded >= 25) [self performSelector:@selector(prefetchTick) withObject:nil afterDelay:0.5];
            else if (!downloaded) self.prefetchHalted = YES;   // 받을 것이 없거나 남은 것은 받지 못함: 다음 비교 때 다시 본다
        });
    });
}
// PP6 종료 뒤 비교가 끝났다: 예약한 줄을 지금 결과로 다시 맞춰 적용한다. 그 사이 같아진 줄은 건너뛴다.
- (void)runQuitApply {
    if (!self.quitKeys || self.busy) return;
    if (YBPresenterRunning()) { self.statusLabel.stringValue = @"PP6가 다시 켜져 예약한 적용을 다음 종료 때로 미룹니다"; return; }
    NSMutableArray *organizerOnly = [NSMutableArray array], *skipped = [NSMutableArray array];
    NSArray *selected = [self rowsToApply:[NSSet setWithArray:self.quitKeys] organizerOnly:organizerOnly], *forced = [self resolveForced:self.quitForced skipped:skipped];
    NSDictionary *conflict = self.quitConflict;
    [self storeQuitKeys:nil forced:nil]; [self refreshApplyButton]; [self refreshStatusItem];
    NSMutableString *note = [NSMutableString stringWithString:OrganizerNote(organizerOnly) ?: @""];
    if (skipped.count) [note appendFormat:@"%@그 사이 할 수 없게 된 강제 동작: %@", note.length ? @"\n" : @"", [skipped componentsJoinedByString:@", "]];
    // 예약할 때 물은 문서는 고른 대로 한다. 예약 뒤(예배 중 등)에 새로 양쪽 수정이 된 문서는 묻지 않았으므로 이번에 건너뛰고 다음 [적용] 때 묻는다.
    NSMutableDictionary *choices = [NSMutableDictionary dictionary]; NSMutableArray *unasked = [NSMutableArray array];
    NSArray *asked = [conflict[@"paths"] isKindOfClass:NSArray.class] ? conflict[@"paths"] : @[];
    for (NSString *path in BothChangedPaths(selected)) {
        if ([asked containsObject:path] && [conflict[@"choice"] isKindOfClass:NSString.class]) choices[path] = conflict[@"choice"];
        else { choices[path] = @"skip"; [unasked addObject:[path stringByDeletingPathExtension]]; }
    }
    if (unasked.count) [note appendFormat:@"%@예약 뒤에 Mac과 서버에서 모두 고쳐져 이번에 건너뜀(다음 [적용] 때 물음): %@", note.length ? @"\n" : @"", [unasked componentsJoinedByString:@", "]];
    if (!selected.count && !forced.count) { [self note:[@"PP6 종료 · 예약한 적용: 그 사이 모두 같아져 할 것이 없음 " stringByAppendingString:note]]; self.statusLabel.stringValue = @"예약한 적용: 할 것이 없었습니다"; return; }
    [self runApply:selected forced:forced choices:choices note:note.length ? note : nil reserved:YES];
}
// 적용을 돌리고 결과를 알린다. 예약한 적용(PP6 종료 뒤, 사람이 없을 수 있음)은 실패했을 때만 창을 띄우고 나머지는 기록·상태 줄로.
- (void)runApply:(NSArray *)selected forced:(NSArray *)forced choices:(NSDictionary *)choices note:(NSString *)organizerNote reserved:(BOOL)reserved {
    self.busy = YES; self.statusLabel.stringValue = reserved ? @"PP6 종료 · 예약한 적용 중" : @"적용 중";
    dispatch_async(self.work, ^{
        NSDictionary *result = nil; NSException *error = nil;
        @try { result = [self.engine syncRows:selected forced:forced automatic:NO choices:choices]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO;
            [self takeEngineNotice];
            if (error) { [self note:[@"적용 실패 · " stringByAppendingString:error.reason ?: @""]]; [self alert:reserved ? @"예약한 적용을 하지 못함" : @"적용하지 못함" text:error.reason]; [self compareNow:nil]; return; }
            NSString *text = Summary(result);
            [self countBackups];
            [self note:[(reserved ? @"PP6 종료 뒤 예약한 적용 · " : @"적용 · ") stringByAppendingString:text.length ? text : @"바뀐 것 없음"]];
            if (organizerNote) text = [text stringByAppendingFormat:@"%@%@", text.length ? @"\n" : @"", organizerNote];
            BOOL failed = [result[@"apply"][@"failed"] count] || [result[@"upload"][@"failed"] count] || [result[@"forced"][@"failed"] count];
            if (!reserved || failed) [self alert:reserved ? @"예약한 적용 · 확인할 것" : @"완료" text:text.length ? text : @"바뀐 것이 없습니다."];
            [self compareNow:nil];
        });
    });
}
// 받은 그림이 있는 폴더를 Finder로 열고 그림을 골라 둔다. 폴더가 여럿이면 처음 세 폴더만.
- (void)revealImages:(NSArray *)paths {
    NSMutableOrderedSet *folders = [NSMutableOrderedSet orderedSet]; NSMutableArray *urls = [NSMutableArray array];
    for (NSString *path in [paths isKindOfClass:NSArray.class] ? paths : @[]) {
        NSString *folder = path.stringByDeletingLastPathComponent;
        if (![folders containsObject:folder]) { if (folders.count >= 3) continue; [folders addObject:folder]; }
        [urls addObject:[NSURL fileURLWithPath:path]];
    }
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}

#pragma mark - 정리 창

// 파일 바이트에서 처음 다른 곳(앞뒤 60자). 슬라이드 내용이 같은데 다르다고 나올 때 원인을 찾는 데 쓴다.
static NSString *DifferenceText(NSString *label, NSData *local, NSData *remote) {
    NSString *a = local ? [[NSString alloc] initWithData:local encoding:NSUTF8StringEncoding] : @"", *b = remote ? [[NSString alloc] initWithData:remote encoding:NSUTF8StringEncoding] : @"";
    if (!a || !b) return [label stringByAppendingString:@": 글자로 읽을 수 없음"];
    if ([a isEqual:b]) return [label stringByAppendingString:@": 같음"];
    NSUInteger i = 0, n = MIN(a.length, b.length);
    while (i < n && [a characterAtIndex:i] == [b characterAtIndex:i]) i++;
    NSUInteger start = i > 60 ? i - 60 : 0;
    NSString *(^cut)(NSString *) = ^NSString *(NSString *text) { return start >= text.length ? @"(끝)" : [[text substringWithRange:NSMakeRange(start, MIN(140, text.length - start))] stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"]; };
    return [NSString stringWithFormat:@"%@(%lu번째 글자, 크기 Mac %lu · 서버 %lu)\nMac: …%@\n서버: …%@", label, (unsigned long)i, (unsigned long)local.length, (unsigned long)remote.length, cut(a), cut(b)];
}
// 파일 그대로의 첫 차이와, Sync가 같은지 판단할 때 쓰는 비교용 글의 첫 차이
static NSString *FirstDifference(NSData *local, NSData *remote) {
    if (local && remote && [local isEqual:remote]) return @"파일 바이트가 같습니다.";
    return [NSString stringWithFormat:@"%@\n\n%@", DifferenceText(@"파일 첫 차이", local, remote),
            DifferenceText(@"비교용으로 맞춘 뒤 첫 차이(사용 기록·경로·XML·RTF 표기·그림 칠 색·자모)", [YB2Engine comparableBytes:local], [YB2Engine comparableBytes:remote])];
}
// 서버·영수증의 UTC 시각(ISO 8601)을 이 Mac의 시간대로: 2026-10-05 18:38
static NSString *LocalTime(NSString *iso) {
    if (!iso.length) return @"";
    static NSDateFormatter *output; static NSISO8601DateFormatter *plain, *fractional; static dispatch_once_t once;
    dispatch_once(&once, ^{
        output = [NSDateFormatter new]; output.dateFormat = @"yyyy-MM-dd HH:mm"; output.timeZone = NSTimeZone.localTimeZone;
        plain = [NSISO8601DateFormatter new];
        fractional = [NSISO8601DateFormatter new]; fractional.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    NSString *text = [iso stringByReplacingOccurrencesOfString:@" " withString:@"T"];
    if (![text hasSuffix:@"Z"] && [text rangeOfString:@"+"].location == NSNotFound) text = [text stringByAppendingString:@"Z"];
    NSDate *date = [plain dateFromString:text] ?: [fractional dateFromString:text];
    return date ? [output stringFromDate:date] : [iso stringByReplacingOccurrencesOfString:@"T" withString:@" "];
}


static NSString *const kListHold = @"확인 필요", *const kListMacDeleted = @"Mac에서 지움",
                *const kListServerOnly = @"서버에만 있는 문서", *const kListCollision = @"같은 이름, 다른 내용", *const kListExternal = @"외부 참조", *const kListImage = @"이미지 보충", *const kListNumbered = @"번호 붙임";
- (NSArray *)reviewItems {
    NSMutableArray *items = [NSMutableArray array];
    NSMutableSet *deletedPaths = [NSMutableSet set];
    for (NSDictionary *row in self.rows) {
        for (NSString *path in row[@"explicitlyDeletedDocuments"]) if (![deletedPaths containsObject:path]) {
            [deletedPaths addObject:path];
            [items addObject:@{@"list": kListMacDeleted, @"title": path, @"path": path, @"detail": @"Mac에서 지움 · 다시 받지 않음", @"item": @{@"path": path}}];
        }
        NSString *status = row[@"status"];
        if ([status isEqual:@"hold"] && [row[@"nodeID"] length]) [items addObject:@{@"list": kListHold, @"title": row[@"name"] ?: @"", @"detail": row[@"reason"] ?: @""}];
        for (NSDictionary *hold in row[@"actionHolds"]) {
            // 서버 휴지통 보류는 다음 비교 전이라도 Mac 파일이 없어졌거나(PP6에서 지움) 서버에서 꺼냈으면 뺀다.
            if ([hold[@"reason"] hasPrefix:@"서버 휴지통에 있음"] && (![self.engine hasLocalDocument:hold[@"path"]] || [[self.engine.receipt ledger:hold[@"path"]][@"state"] isEqual:@"active"])) continue;
            [items addObject:@{@"list": kListHold, @"title": hold[@"path"], @"path": hold[@"path"], @"detail": hold[@"reason"] ?: @""}];
        }
        if ([row[@"macDeleted"] boolValue]) [items addObject:@{@"list": kListMacDeleted, @"title": row[@"name"] ?: @"", @"detail": @"예배 · 데일리 창에서 체크하면 다시 받습니다"}];
    }
    NSDictionary *check = [self.engine lastFullCheck];
    // 서버에만 있는 문서는 지난 전체 확인의 결과다. 그 뒤 Mac에 파일이 생겼거나(다른 길로 받음) 서버에서 휴지통·보관함으로 갔으면 뺀다.
    for (NSDictionary *item in check[@"serverOnly"]) {
        NSString *state = [self.engine.receipt ledger:item[@"path"]][@"state"];
        if ([self.engine hasLocalDocument:item[@"path"]] || (state && ![state isEqual:@"active"])) continue;
        [items addObject:@{@"list": kListServerOnly, @"title": item[@"path"], @"path": item[@"path"], @"detail": @"Mac에 없음 · 받거나 서버 휴지통으로", @"item": item}];
    }
    for (NSDictionary *item in check[@"macDeleted"]) if (![deletedPaths containsObject:item[@"path"]]) [items addObject:@{@"list": kListMacDeleted, @"title": item[@"path"], @"path": item[@"path"], @"detail": @"문서 · 서버에는 사용 중", @"item": item}];
    for (NSDictionary *item in check[@"collisions"]) [items addObject:@{@"list": kListCollision, @"title": item[@"path"], @"path": item[@"path"], @"detail": @"Mac과 서버의 내용이 다르고 같은 이력이 없음", @"item": item}];
    // 외부 참조: 동영상은 아직 정리하지 않으므로 이미지 등만 보여 준다.
    NSSet *videos = [NSSet setWithArray:@[@"mov", @"mp4", @"m4v", @"avi", @"wmv", @"mpg", @"mpeg", @"mkv", @"flv", @"webm", @"3gp", @"mts", @"m2ts"]];
    for (NSDictionary *item in check[@"external"]) {
        NSArray *references = [item[@"references"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *reference, NSDictionary *b) {
            return ![videos containsObject:reference.pathExtension.lowercaseString]; }]];
        if (references.count) [items addObject:@{@"list": kListExternal, @"title": item[@"path"], @"path": item[@"path"], @"detail": [references componentsJoinedByString:@", "], @"item": @{@"path": item[@"path"], @"references": references}}];
    }
    for (NSDictionary *item in check[@"imageFill"]) [items addObject:@{@"list": kListImage, @"title": [item[@"path"] lastPathComponent], @"path": item[@"path"], @"detail": @"서버에 있고 이 Mac에 없음", @"item": item}];
    for (NSDictionary *item in [self.engine numberedLog]) [items addObject:@{@"list": kListNumbered, @"title": item[@"path"], @"path": item[@"target"], @"detail": [NSString stringWithFormat:@"Mac 파일 → %@ · %@", item[@"target"], LocalTime(item[@"at"])], @"item": item}];
    return items;
}
- (void)refreshReview {
    NSUInteger count = 0;
    for (NSDictionary *item in [self reviewItems]) if (![item[@"list"] isEqual:kListNumbered]) count++;
    self.reviewButton.hidden = count == 0;
    self.reviewButton.title = [NSString stringWithFormat:@"확인 필요 %lu · 정리 열기", (unsigned long)count];
    if (self.organizer.visible) [self reloadOrganizer];
}
- (void)runFullCheckIfDue { if ([self.engine fullCheckDue]) [self startFullCheck]; }
// 전체 확인은 읽기만 뒤에서 돌리고(데일리 창 버튼을 잠그지 않음), 영수증 쓰기만 작업 큐에 넣는다.
- (void)startFullCheck {
    if (self.checking) return;
    self.checking = YES; self.organizerStatus.stringValue = @"전체 확인 중";
    YB2Engine *engine = self.engine;
    dispatch_async(self.work, ^{
        @try { [engine checkChanges]; }
        @catch (NSException *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ self.checking = NO; self.statusLabel.stringValue = [@"전체 확인 실패 · " stringByAppendingString:error.reason ?: @""]; [self note:self.statusLabel.stringValue]; [self reloadOrganizer]; });
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *scan = nil; NSException *error = nil;
        @try { scan = [engine scanFullCheck]; } @catch (NSException *e) { error = e; }
        void (^finish)(NSException *) = ^(NSException *failure) { dispatch_async(dispatch_get_main_queue(), ^{
            self.checking = NO;
            if (failure) self.statusLabel.stringValue = [@"전체 확인 실패 · " stringByAppendingString:failure.reason ?: @""];
            [self note:failure ? [@"전체 확인 실패 · " stringByAppendingString:failure.reason ?: @""] : @"전체 확인 끝"];
            [self refreshReview]; [self reloadOrganizer];
            if (!failure) [self compareNow:nil];   // 데일리 창 줄(서버 휴지통 보류 등)도 지금 Mac 파일로 다시 맞춘다
        }); };
        if (error) { finish(error); return; }
        dispatch_async(self.work, ^{
            NSException *failure = nil;
            @try { if (engine == self.engine) [engine saveFullCheck:scan]; } @catch (NSException *e) { failure = e; }
            finish(failure);
        });
        });
    });
}
- (void)buildOrganizer {
    NSRect frame = NSMakeRect(0, 0, 980, 514);
    self.organizer = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    self.organizer.title = @"예배온 Sync 2 · 정리"; self.organizer.delegate = self; self.organizer.releasedWhenClosed = NO; self.organizer.minSize = NSMakeSize(940, 394);
    NSView *content = self.organizer.contentView; CGFloat w = frame.size.width, h = frame.size.height;
    NSTextField *help = Label(@"할 일만 모았습니다. 버튼을 누를 때만 Mac·서버가 바뀝니다.", NSMakeRect(16, h - 30, w - 32, 18), 12);
    help.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; [content addSubview:help];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 186, w - 32, h - 224)];
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; scroll.hasVerticalScroller = YES; scroll.borderType = NSBezelBorder;
    self.organizerTable = [[NSTableView alloc] initWithFrame:scroll.bounds];
    self.organizerTable.dataSource = self; self.organizerTable.delegate = self; self.organizerTable.rowHeight = 22; self.organizerTable.allowsMultipleSelection = YES;
    self.organizerTable.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    for (NSArray *spec in @[@[@"list", @"구분", @150], @[@"title", @"항목", @300], @[@"detail", @"설명", @440]]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:spec[0]]; column.title = spec[1]; column.width = [spec[2] doubleValue]; column.editable = NO;
        [self.organizerTable addTableColumn:column];
    }
    scroll.documentView = self.organizerTable; [content addSubview:scroll];
    // 고른 항목 칸: 이름, 그 종류에 맞는 버튼만, 누르면 무엇이 바뀌는지 한 줄
    // 바탕(NSBox)은 뒤에 깔고 이름·버튼은 보통 칸에 둔다(NSBox 안의 버튼은 잘린다).
    NSView *inner = [[NSView alloc] initWithFrame:NSMakeRect(16, 86, w - 32, 92)];
    inner.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin; [content addSubview:inner];
    NSBox *box = [[NSBox alloc] initWithFrame:inner.bounds];
    box.boxType = NSBoxCustom; box.cornerRadius = 5; box.borderColor = [NSColor colorWithCalibratedWhite:0.78 alpha:1];
    box.fillColor = [NSColor colorWithCalibratedWhite:0.97 alpha:1]; box.titlePosition = NSNoTitle;
    box.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [inner addSubview:box];
    CGFloat bw = w - 32;
    self.organizerTitle = Label(@"", NSMakeRect(12, 64, bw - 24, 18), 13); self.organizerTitle.autoresizingMask = NSViewWidthSizable; [inner addSubview:self.organizerTitle];
    self.organizerHint = Label(@"", NSMakeRect(12, 6, bw - 24, 16), 11); self.organizerHint.textColor = NSColor.secondaryLabelColor; self.organizerHint.autoresizingMask = NSViewWidthSizable; [inner addSubview:self.organizerHint];
    NSArray *actions = @[@[@"preview", @"그림 보기"], @[@"trashMac", @"Mac에서도 지우기"], @[@"untrash", @"서버에서 꺼내기"], @[@"diff", @"차이 보기"], @[@"server", @"서버 것 받기"], @[@"mac", @"Mac 것 올리기"], @[@"number", @"둘 다 두기"], @[@"trash", @"서버 휴지통으로"], @[@"image", @"이미지 받기"], @[@"import", @"그림 가져오기"], @[@"removeNumbered", @"번호 사본 지우기"], @[@"web", @"웹에서 보기"]];
    NSMutableDictionary *buttons = [NSMutableDictionary dictionary];
    for (NSArray *spec in actions) {
        NSButton *button = Button(spec[1], NSMakeRect(12, 28, 80, 28), self, @selector(organizerAction:));
        button.identifier = spec[0]; button.autoresizingMask = NSViewMaxXMargin; button.hidden = YES;
        [inner addSubview:button]; buttons[spec[0]] = button;
    }
    self.organizerButtons = buttons;
    // 아래 첫 줄: 전체 확인 · 상태 · [목록 복사]. 둘째 줄: 백업 폴더 열기 · 백업 정리 · 백업 회차 수와 크기.
    NSButton *check = Button(@"전체 확인 지금", NSMakeRect(16, 48, 130, 28), self, @selector(fullCheckNow:)); check.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    self.organizerStatus = Label(@"", NSMakeRect(156, 54, w - 282, 18), 12); self.organizerStatus.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    self.reviewCopyButton = Button(@"목록 복사", NSMakeRect(w - 116, 48, 100, 28), self, @selector(copyReview:));
    self.reviewCopyButton.toolTip = @"확인 필요 목록과 그 항목들의 Mac·서버 상태를 글로 복사합니다. Claude에게 붙여 넣으면 처리 방안을 제안받을 수 있습니다.";
    NSButton *openBackups = Button(@"백업 폴더 열기", NSMakeRect(16, 12, 130, 28), self, @selector(openBackups:)); openBackups.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    self.backupCleanButton = Button(@"백업 정리…", NSMakeRect(152, 12, 110, 28), self, @selector(cleanBackups:)); self.backupCleanButton.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    self.backupCleanButton.toolTip = @"가장 최근 적용(마지막 적용 되돌리기에 쓰임)만 남기고 나머지 백업을 macOS 휴지통으로 옮깁니다.";
    self.backupLabel = Label(@"", NSMakeRect(272, 18, w - 288, 18), 11); self.backupLabel.textColor = NSColor.secondaryLabelColor; self.backupLabel.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    for (NSView *view in @[check, self.organizerStatus, self.reviewCopyButton, openBackups, self.backupCleanButton, self.backupLabel]) [content addSubview:view];
}
#pragma mark - 오른쪽 클릭 강제 동작

// 데일리 창 한 줄이 가리키는 문서 경로. 오른쪽 클릭 강제 동작과 원격 강제 동작이 같이 쓴다.
static NSArray *RowDocumentPaths(NSDictionary *row) {
    NSMutableOrderedSet *paths = [NSMutableOrderedSet orderedSet];
    for (NSString *key in @[@"serviceDocuments", @"explicitlyDeletedDocuments", @"macDeletedDocuments", @"missingLocal", @"macOnlyDocuments", @"macChangedDocuments", @"macNewDocuments"]) for (id path in row[key]) if ([path isKindOfClass:NSString.class]) [paths addObject:path];
    for (NSDictionary *doc in row[@"documents"]) if ([doc[@"path"] isKindOfClass:NSString.class]) [paths addObject:doc[@"path"]];
    return [paths.array sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}
// 비교 엔진의 같은 결과로 예배 요약과 문서별 상태를 표시한다.
static NSString *DocumentComparisonLabel(NSDictionary *row, NSString *path) {
    NSString *reason = row[@"macChangedReasons"][path];
    if ([reason isEqual:@"both-changed"]) return @"양쪽 수정 · 충돌";
    if ([reason isEqual:@"technical"]) return @"내용 다름 · 공통 이력 없음";
    if ([row[@"explicitlyDeletedDocuments"] containsObject:path]) return @"Mac에서 삭제 · 다시 받지 않음";
    if ([row[@"macDeletedDocuments"] containsObject:path]) return @"Mac에서 삭제 · 다시 받기 대기";
    if ([row[@"macOnlyDocuments"] containsObject:path]) return @"Mac에서 수정 · 올리기 대기";
    if ([row[@"revertedDocuments"] containsObject:path]) return @"Mac이 이전 내용으로 돌아감 · 받기 대기";
    if ([row[@"macNewDocuments"] containsObject:path]) return @"Mac에서 만듦 · 올리기 대기";
    for (NSDictionary *doc in row[@"documents"]) if ([doc[@"path"] isEqual:path]) return @"서버 내용 받기 대기";
    if ([row[@"missingLocal"] containsObject:path]) return @"서버 원본·Mac 파일 없음";
    for (NSDictionary *item in row[@"plan"][@"items"]) if ([item[@"path"] isEqual:path] && [item[@"issue"] isEqual:@"missing"]) return @"서버 원본 없음";
    for (NSDictionary *item in row[@"usageOnly"]) if ([item[@"path"] isEqual:path]) return @"내용 같음 · 사용일만 변경";
    for (NSDictionary *doc in row[@"plan"][@"documents"]) if ([doc[@"path"] isEqual:path]) return @"내용 같음";
    return @"비교 정보 없음 · 다시 비교 필요";
}
// 문서 하나에 할 수 있는 강제 동작. 실제로 불가능한 것(파일이 없음 등)만 NO.
- (NSDictionary *)forceState:(NSString *)path {
    BOOL mac = [self.engine hasLocalDocument:path];
    NSDictionary *entry = [self.engine.receipt ledger:path]; NSString *state = entry[@"state"];
    BOOL server = [entry[@"id"] length] > 0, active = server && ![state isEqual:@"trashed"];
    return @{@"where": [NSString stringWithFormat:@"%@ · %@", mac ? @"Mac 있음" : @"Mac 없음", !server ? @"서버 없음" : active ? @"서버 있음" : @"서버 휴지통"],
             @"diff": @(mac && server), @"server": @(active), @"mac": @(mac && server), @"trashServer": @(active), @"trashMac": @(mac), @"web": @(server)};
}
// 권장과 상관없이 문서 하나에 할 수 있는 동작. 실제로 불가능한 것(파일이 없음 등)만 끈다.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != self.table.menu) return;
    [menu removeAllItems];
    NSInteger index = self.table.clickedRow;
    if (index < 0 || index >= (NSInteger)self.rows.count) return;
    NSDictionary *row = self.rows[index];
    NSArray *paths = RowDocumentPaths(row);
    NSMenuItem *head = [menu addItemWithTitle:[NSString stringWithFormat:@"강제 동작 · %@ (고르면 예약, [적용] 때 함께 실행)", row[@"name"] ?: @""] action:nil keyEquivalent:@""]; head.enabled = NO;
    if (self.reservations.count) { NSMenuItem *clear = [menu addItemWithTitle:[NSString stringWithFormat:@"예약 모두 취소 (%lu개)", (unsigned long)self.reservations.count] action:@selector(clearReservations:) keyEquivalent:@""]; clear.target = self; }
    BOOL orderAvailable = [@[@"same", @"receive", @"mac"] containsObject:row[@"status"] ?: @""] && [row[@"plan"][@"applicable"] boolValue];
    for (NSArray *spec in @[@[@"server", @"재생목록을 서버 순서로 덮어쓰기"], @[@"mac", @"재생목록을 Mac 순서로 덮어쓰기"]]) {
        NSMenuItem *item = [menu addItemWithTitle:spec[1] action:@selector(forceOrder:) keyEquivalent:@""];
        item.target = self; item.representedObject = @{@"direction": spec[0], @"row": row};
        item.enabled = !self.busy && orderAvailable && ([spec[0] isEqual:@"server"] || [row[@"localXML"] length] > 0);
        NSDictionary *reserved = [self reservationOf:@"order" value:row[@"key"]];
        item.state = reserved && [reserved[@"fromServer"] boolValue] == [spec[0] isEqual:@"server"] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    if (!paths.count) { NSMenuItem *none = [menu addItemWithTitle:@"이 예배에 문서가 없습니다" action:nil keyEquivalent:@""]; none.enabled = NO; return; }
    [menu addItem:NSMenuItem.separatorItem];
    for (NSString *path in paths) {
        NSDictionary *state = [self forceState:path];
        NSDictionary *reserved = [self reservationOf:@"document" value:path];
        NSMenuItem *docItem = [menu addItemWithTitle:[NSString stringWithFormat:@"%@  (%@)%@", path.stringByDeletingPathExtension, DocumentComparisonLabel(row, path), reserved ? @" · 예약됨" : @""] action:nil keyEquivalent:@""];
        NSMenu *actions = [NSMenu new]; actions.autoenablesItems = NO;
        for (NSArray *spec in @[@[@"diff", @"차이 보기"], @[@"server", @"서버 것 받기 (Mac 파일을 서버 것으로)"], @[@"mac", @"Mac 것 올리기 (서버를 Mac 것으로)"],
                                @[@"trashServer", @"서버 휴지통으로"], @[@"trashMac", @"Mac에서 지우기 (macOS 휴지통)"], @[@"web", @"웹에서 보기"]]) {
            NSMenuItem *item = [actions addItemWithTitle:spec[1] action:@selector(forceDocument:) keyEquivalent:@""];
            item.target = self; item.enabled = [state[spec[0]] boolValue] && !self.busy; item.representedObject = @{@"action": spec[0], @"path": path, @"key": row[@"key"] ?: @""};
            item.state = [reserved[@"action"] isEqual:spec[0]] ? NSControlStateValueOn : NSControlStateValueOff;
        }
        docItem.submenu = actions;
    }
}
// 강제 동작은 바로 하지 않고 예약한다. 같은 것을 다시 고르면 취소, 같은 문서·예배의 다른 동작을 고르면 바꾼다.
// 예약은 [적용] 한 번에 고른 줄과 함께 돌고, 끝나면 한 번만 다시 비교한다(동작마다 전체 비교를 다시 하지 않는다).
- (NSDictionary *)reservationOf:(NSString *)kind value:(NSString *)value {
    for (NSDictionary *item in self.reservations) if ([item[@"kind"] isEqual:kind] && [([kind isEqual:@"order"] ? item[@"key"] : item[@"path"]) isEqual:value]) return item;
    return nil;
}
- (void)toggleReservation:(NSDictionary *)item value:(NSString *)value {
    NSDictionary *existing = [self reservationOf:item[@"kind"] value:value];
    if (existing) [self.reservations removeObject:existing];
    if (!existing || ![existing[@"label"] isEqual:item[@"label"]]) [self.reservations addObject:item];
    [self refreshReservations];
}
- (void)clearReservations:(id)sender { [self.reservations removeAllObjects]; [self refreshReservations]; }
- (void)refreshReservations {
    [self.table reloadData]; [self refreshApplyButton]; [self showSelectedDetail];
    self.statusLabel.stringValue = self.reservations.count ? [NSString stringWithFormat:@"강제 동작 예약 %lu개 · [적용]을 누르면 함께 실행", (unsigned long)self.reservations.count] : self.summary ?: @"";
}
- (void)forceOrder:(NSMenuItem *)sender {
    if (self.busy) return;
    NSDictionary *row = sender.representedObject[@"row"];
    BOOL fromServer = [sender.representedObject[@"direction"] isEqual:@"server"];
    NSString *label = [NSString stringWithFormat:@"%@ · %@ 순서로 덮어쓰기", row[@"name"] ?: @"", fromServer ? @"서버" : @"Mac"];
    [self toggleReservation:@{@"kind": @"order", @"key": row[@"key"] ?: @"", @"fromServer": @(fromServer), @"label": label} value:row[@"key"] ?: @""];
}

- (void)forceDocument:(NSMenuItem *)sender {
    NSString *action = sender.representedObject[@"action"], *path = sender.representedObject[@"path"], *name = path.stringByDeletingPathExtension;
    if ([action isEqual:@"diff"]) { [self showDiffForPath:path]; return; }
    if ([action isEqual:@"web"]) { NSString *link = [self.engine webLink:path]; if (link) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:link]]; return; }
    if (self.busy) return;
    NSDictionary *words = @{@"server": @"서버 것 받기", @"mac": @"Mac 것 올리기", @"trashServer": @"서버 휴지통으로", @"trashMac": @"Mac에서 지우기"};
    [self toggleReservation:@{@"kind": @"document", @"key": sender.representedObject[@"key"] ?: @"", @"path": path, @"action": action, @"label": [NSString stringWithFormat:@"%@ · %@", name, words[action] ?: action]} value:path];
}

- (void)windowWillClose:(NSNotification *)note {
    if (note.object != self.organizer || !self.organizerDirty) return;
    self.organizerDirty = NO; [self compareNow:nil];
}
- (void)showOrganizer:(id)sender {
    if (!self.organizer) [self buildOrganizer];
    [self reloadOrganizer]; [self countBackups];
    [self.organizer makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}
- (void)reloadOrganizer {
    NSInteger keep = self.organizerTable.selectedRow;
    self.organizerRows = [[self reviewItems] mutableCopy];
    [self.organizerTable reloadData];
    // 처리한 줄이 빠지면 같은 자리의 다음 줄을 고른다(이어서 처리)
    if (keep >= 0 && self.organizerRows.count) [self.organizerTable selectRowIndexes:[NSIndexSet indexSetWithIndex:MIN((NSUInteger)keep, self.organizerRows.count - 1)] byExtendingSelection:NO];
    NSDictionary *check = [self.engine lastFullCheck], *last = [self.engine lastApply];
    NSString *at = check[@"at"] ? LocalTime(check[@"at"]) : @"아직 없음";
    NSString *counts = check[@"at"] ? [NSString stringWithFormat:@" · 처음 대조로 같음 %@ · 확인 필요 %lu", check[@"remembered"] ?: @"-", (unsigned long)[check[@"collisions"] count] + [check[@"macDeleted"] count] + [check[@"serverOnly"] count]] : @"";
    if (!self.checking) self.organizerStatus.stringValue = [NSString stringWithFormat:@"지난 전체 확인 %@%@%@", at, counts, last ? [NSString stringWithFormat:@" · 되돌릴 수 있는 적용 %@", LocalTime(last[@"at"])] : @""];
    [self refreshOrganizerButtons];
}
- (NSDictionary *)selectedReview {
    NSArray *items = [self selectedReviews];
    return items.count == 1 ? items[0] : nil;
}
- (NSArray *)selectedReviews {
    NSMutableArray *items = [NSMutableArray array];
    [self.organizerTable.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) { if (index < self.organizerRows.count) [items addObject:self.organizerRows[index]]; }];
    return items;
}
// 여러 줄을 골라도 되는 버튼(서버 것으로·Mac 것 올리기·서버 휴지통으로·이미지 받기)은 고른 줄이 모두 같은 구분일 때 켠다.
// 고른 항목 종류에 맞는 버튼만 보이고, 첫 버튼(주로 할 일)이 무엇을 바꾸는지 아래 줄에 적는다. 버튼마다 마우스 설명도 같다.
static NSString *ActionHint(NSString *action, NSString *list) {
    if ([action isEqual:@"server"] && [list isEqual:kListServerOnly]) return @"문서와 연결 이미지를 받습니다. 재생목록은 바꾸지 않습니다.";
    if ([action isEqual:@"server"] && [list isEqual:kListMacDeleted]) return @"다시 받기: 서버 것을 이 Mac에 다시 받습니다.";
    if ([action isEqual:@"trashMac"]) return @"Mac에서도 지우기: 서버 휴지통에 있는 문서의 Mac 파일을 macOS 휴지통으로 옮깁니다(백업 폴더에도 사본). Mac에서 고친 내용은 버립니다.";
    if ([action isEqual:@"untrash"]) return @"서버에서 꺼내기: 서버 휴지통에서 꺼내 다시 쓰는 문서로 돌립니다. Mac에서 고친 내용은 다음 비교에서 올리기 대기로 보입니다.";
    if ([action isEqual:@"preview"]) return [list isEqual:kListExternal] ? @"그림 보기: 이 문서가 가리키는 이 Mac의 그림을 작은 창에 띄웁니다." : @"그림 보기: 서버에 있는 그 그림을 받아 작은 창에 띄웁니다(파일로 저장하지 않음). 창을 열어 둔 채 다른 줄을 고르면 바뀝니다.";
    return @{@"diff": @"차이 보기: 슬라이드별로 Mac·서버 내용을 나란히 봅니다. 코드를 복사해 물어볼 수 있습니다.",
             @"server": @"서버 것 받기: Mac 파일을 서버 내용으로 바꾸고, Mac 것은 백업 폴더와 서버 보관본에 남깁니다.",
             @"mac": @"Mac 것 올리기: Mac 내용을 서버의 새 버전으로 올립니다. 그전 서버 내용은 이력에 남습니다.",
             @"number": @"둘 다 두기: Mac 파일을 ‘이름 2’로 바꿔 올리고, 원래 이름에는 서버 것을 받습니다.",
             @"trash": @"서버 휴지통으로: 서버 문서를 휴지통으로 옮깁니다. 웹 휴지통에서 꺼낼 수 있습니다.",
             @"image": @"이미지 받기: 서버에서 이미지를 받아 그 자리에 둡니다.",
             @"import": @"그림 가져오기: 그림을 PP6 미디어 폴더 YebaeOn/으로 복사하고 문서 경로를 바꿔 서버에도 올립니다. 원래 그림은 그대로 둡니다.",
             @"removeNumbered": @"번호 사본 지우기: Mac의 번호 파일은 macOS 휴지통으로(백업 사본 남김), 서버 문서는 서버 휴지통으로 옮깁니다. 원래 문서는 그대로입니다.",
             @"web": @"웹에서 보기: Studio에서 서버 것을 엽니다."}[action] ?: @"";
}
- (void)refreshOrganizerButtons {
    NSArray *items = [self selectedReviews]; NSDictionary *item = items.count == 1 ? items[0] : nil;
    NSSet *lists = [NSSet setWithArray:[items valueForKey:@"list"]]; NSString *list = lists.count == 1 ? lists.anyObject : nil;
    BOOL idle = !self.busy, docs = items.count > 0, single = item != nil;
    for (NSDictionary *each in items) if (![each[@"path"] hasSuffix:@".pro6"]) docs = NO;
    // 서버 휴지통 보류: 서버에서 꺼내기, 또는(Mac 예배가 쓰지 않으면) Mac에서도 지우기
    BOOL trashHolds = items.count > 0, stillUsed = NO;
    for (NSDictionary *each in items) { if (![each[@"detail"] hasPrefix:@"서버 휴지통에 있음"]) trashHolds = NO; if ([each[@"detail"] rangeOfString:@"예배가 아직 씀"].location != NSNotFound) stillUsed = YES; }
    BOOL web = single && docs && [self.engine webLink:item[@"path"]] != nil;
    NSArray *shown = @[]; NSString *note = nil;
    if ([list isEqual:kListCollision]) shown = single ? (web ? @[@"diff", @"server", @"mac", @"number", @"web"] : @[@"diff", @"server", @"mac", @"number"]) : @[@"server", @"mac"];
    else if ([list isEqual:kListHold] && docs && trashHolds) shown = stillUsed ? @[@"untrash"] : @[@"trashMac", @"untrash"];
    else if ([list isEqual:kListHold] && docs) shown = single ? (web ? @[@"diff", @"web"] : @[@"diff"]) : @[];
    else if ([list isEqual:kListServerOnly] && docs) shown = web ? @[@"server", @"trash", @"web"] : @[@"server", @"trash"];
    else if ([list isEqual:kListMacDeleted] && docs) shown = @[@"server", @"trash"];
    else if ([list isEqual:kListImage]) shown = single ? @[@"preview", @"image"] : @[@"image"];
    else if ([list isEqual:kListExternal]) shown = [(single ? @[@"preview", @"import"] : @[@"import"]) arrayByAddingObjectsFromArray:web ? @[@"web"] : @[]];
    else if ([list isEqual:kListNumbered]) shown = @[@"removeNumbered"];
    if (!items.count) { self.organizerTitle.stringValue = @"목록에서 항목을 고르세요."; note = @""; }
    else if (!list) { self.organizerTitle.stringValue = [NSString stringWithFormat:@"%lu개 고름", (unsigned long)items.count]; note = @"같은 구분끼리만 함께 처리할 수 있습니다."; }
    else self.organizerTitle.stringValue = single ? [NSString stringWithFormat:@"%@ · %@", item[@"title"] ?: @"", list] : [NSString stringWithFormat:@"%lu개 · %@", (unsigned long)items.count, list];
    CGFloat x = 12;
    for (NSString *key in @[@"preview", @"trashMac", @"untrash", @"diff", @"server", @"mac", @"number", @"trash", @"image", @"import", @"removeNumbered", @"web"]) {
        NSButton *button = self.organizerButtons[key]; BOOL visible = [shown containsObject:key];
        button.hidden = !visible; button.enabled = idle && visible;
        if ([key isEqual:@"server"]) button.title = [list isEqual:kListMacDeleted] ? @"다시 받기" : @"서버 것 받기";
        button.toolTip = ActionHint(key, list);
        if (!visible) continue;
        [button sizeToFit]; NSRect fit = button.frame; fit.size.width += 12; fit.origin = NSMakePoint(x, 28); button.frame = fit; x += fit.size.width + 6;
    }
    self.organizerHint.stringValue = note ?: (shown.count ? ActionHint(shown[([shown.firstObject isEqual:@"diff"] || [shown.firstObject isEqual:@"preview"]) && shown.count > 1 ? 1 : 0], list) : @"");
    // 백업 정리는 다른 버튼처럼 작업 중·전체 확인 중·PP6 실행 중이면 막는다. 남길 회차 말고 옮길 것이 없어도 끈다.
    NSUInteger movable = [self.backupInfo[@"count"] unsignedIntegerValue] - ([self.backupInfo[@"keep"] length] ? 1 : 0);
    self.backupCleanButton.enabled = idle && !self.checking && !YBPresenterRunning() && self.backupInfo && movable > 0;
    self.reviewCopyButton.enabled = !self.copyingReview;
}
// 작업 큐에서 돌리고 끝나면 목록을 새로 그린다.
- (void)runOrganizer:(NSString *)message task:(id (^)(void))task done:(void (^)(id result))done {
    if (self.busy) return;
    self.busy = YES; self.statusLabel.stringValue = message; self.organizerStatus.stringValue = message;
    dispatch_async(self.work, ^{
        id result = nil; NSException *error = nil;
        @try { result = task(); } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO; self.statusLabel.stringValue = error ? error.reason : @"완료";
            [self refreshReview]; [self reloadOrganizer]; [self countBackups];
            if (error) { [self note:[NSString stringWithFormat:@"%@ 실패 · %@", message, error.reason ?: @""]]; [self alert:@"하지 못함" text:error.reason]; }
            else if (done) done(result);
        });
    });
}
- (void)fullCheckNow:(id)sender { [self startFullCheck]; }
- (void)undoLastApply:(id)sender {
    NSDictionary *last = [self.engine lastApply];
    if (!last) { [self alert:@"되돌릴 적용이 없습니다" text:@"가장 최근 적용 하나만 되돌릴 수 있고, 이미 되돌렸으면 다시 할 수 없습니다."]; return; }
    NSAlert *confirm = [NSAlert new]; confirm.messageText = @"마지막 적용을 되돌릴까요?";
    confirm.informativeText = [NSString stringWithFormat:@"%@\n%@\n\n적용 뒤 다시 바뀐 파일은 건너뜁니다. 적용 때 새로 받은 문서는 macOS 휴지통으로 옮깁니다. PP6를 종료해 주세요.", LocalTime(last[@"at"]), [last[@"applied"] componentsJoinedByString:@", "]];
    [confirm addButtonWithTitle:@"되돌리기"]; [confirm addButtonWithTitle:@"취소"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    [self runOrganizer:@"되돌리는 중" task:^id{ return [self.engine undoLastApply]; } done:^(NSDictionary *result) {
        NSMutableString *text = [NSMutableString string];
        if ([result[@"restored"] count]) [text appendFormat:@"되돌림: %@\n", [result[@"restored"] componentsJoinedByString:@", "]];
        if ([result[@"skipped"] count]) [text appendFormat:@"건너뜀: %@\n", [result[@"skipped"] componentsJoinedByString:@", "]];
        [self alert:@"되돌렸습니다" text:[text stringByAppendingString:@"\n데일리 창에서 다시 비교합니다."]];
        [self compareNow:nil];
    }];
}
// 문서 차이 창(정리 창 [차이 보기]와 오른쪽 클릭 메뉴)
- (void)showDiffForPath:(NSString *)path {
    [self runOrganizer:@"차이 준비 중" task:^id{
            NSData *local = YBReadSafeFile(self.root, path, NULL), *remote = [self.engine serverBytes:path];
            NSDictionary *a = local ? PP6ParseDocumentData(local, path, @[], @{}, @[], @{}, YES) : nil, *b = remote ? PP6ParseDocumentData(remote, path, @[], @{}, @[], @{}, YES) : nil;
            YBRequire(![a[@"parseError"] length] && ![b[@"parseError"] length], @"문서 내용을 분석하지 못했습니다.");
            return @{@"local": a ?: @{}, @"remote": b ?: @{}, @"bytes": FirstDifference(local, remote), @"localFile": local ?: NSNull.null, @"remoteFile": remote ?: NSNull.null};
        } done:^(NSDictionary *result) {
            NSAlert *alert = [NSAlert new]; alert.messageText = [@"문서 비교 · " stringByAppendingString:path];
            alert.informativeText = [@"슬라이드를 골라 양쪽 내용을 보세요. 정하는 것은 정리 창 버튼으로 합니다.\n\n" stringByAppendingString:result[@"bytes"]];
            YBDocumentComparison *comparison = [[YBDocumentComparison alloc] initWithLocal:result[@"local"] remote:result[@"remote"]];
            comparison.localFile = [result[@"localFile"] isKindOfClass:NSData.class] ? result[@"localFile"] : nil;
            comparison.remoteFile = [result[@"remoteFile"] isKindOfClass:NSData.class] ? result[@"remoteFile"] : nil;
            alert.accessoryView = comparison;
            [alert addButtonWithTitle:@"닫기"]; [alert runModal];
        }];
}
- (void)organizerAction:(NSButton *)sender {
    NSArray *items = [self selectedReviews]; NSDictionary *item = items.firstObject; NSString *path = item[@"path"], *action = sender.identifier;
    if (!item) return;
    if ([action isEqual:@"web"]) { NSString *link = [self.engine webLink:path]; if (link) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:link]]; return; }
    if ([action isEqual:@"diff"]) { [self showDiffForPath:path]; return; }
    if ([action isEqual:@"preview"]) { [self showPreview:item]; return; }
    NSDictionary *words = @{@"server": @"서버 것으로 바꿀까요? Mac 것은 백업 폴더와 서버 보관본에 남습니다.", @"mac": @"Mac 것을 서버의 새 버전으로 올릴까요? 서버의 그전 내용은 이력에 남습니다.",
                            @"number": @"Mac 파일에 번호를 붙여(예: 이름 2) 둘 다 둘까요? 재생목록 참조도 고치고, 원래 이름에는 서버 것을 받습니다.", @"trash": @"서버 휴지통으로 옮길까요? 웹 휴지통에서 꺼낼 수 있습니다.", @"image": @"서버에서 이 이미지를 받아 그 자리에 둘까요?",
                            @"import": @"그림을 PP6 미디어 폴더 YebaeOn/으로 복사하고 문서 안 경로를 바꿀까요? 바꾸기 전 문서는 백업 폴더에 남고, 서버와 맞춰 본 문서는 서버에도 올립니다.",
                            @"removeNumbered": @"번호 붙은 사본을 지울까요? Mac 파일은 macOS 휴지통(백업 폴더에도 사본), 서버 문서는 서버 휴지통으로 옮깁니다. 원래 문서는 그대로 둡니다.",
                            @"trashMac": @"서버 휴지통에 있는 이 문서를 Mac에서도 지울까요? Mac 파일은 macOS 휴지통으로 옮기고 백업 폴더에도 사본을 남깁니다. PP6를 종료해 주세요.",
                            @"untrash": @"서버 휴지통에서 꺼낼까요? 다시 쓰는 문서가 되고, Mac에서 고친 내용은 다음 비교에서 올리기 대기로 보입니다."};
    NSAlert *confirm = [NSAlert new]; confirm.messageText = items.count == 1 ? (item[@"title"] ?: @"") : [NSString stringWithFormat:@"%lu개 항목", (unsigned long)items.count];
    confirm.informativeText = [action isEqual:@"server"] && [item[@"list"] isEqual:kListServerOnly] ? @"고른 문서와 연결 이미지를 이 Mac에 받을까요? 재생목록은 바꾸지 않습니다." : [action isEqual:@"server"] && [item[@"list"] isEqual:kListMacDeleted] ? @"서버 것을 이 Mac에 다시 받을까요?" : words[action] ?: @"";
    [confirm addButtonWithTitle:@"진행"]; [confirm addButtonWithTitle:@"취소"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    if ([action isEqual:@"number"]) {
        [self runOrganizer:@"정리 중" task:^id{ return [self.engine keepBothNumbered:path]; } done:^(id result) { [self alert:@"번호를 붙였습니다" text:[NSString stringWithFormat:@"Mac 파일은 ‘%@’(으)로 서버에 올렸고, ‘%@’에는 서버 것을 받았습니다.", result, path]]; }];
        return;
    }
    // 여러 개: 하나씩 처리하고 실패한 것만 모아 보여 준다.
    [self runOrganizer:@"정리 중" task:^id{
        NSMutableArray *failures = [NSMutableArray array], *images = [NSMutableArray array]; NSUInteger index = 0;
        for (NSDictionary *each in items) {
            index++; NSString *target = each[@"path"];
            dispatch_async(dispatch_get_main_queue(), ^{ self.organizerStatus.stringValue = [NSString stringWithFormat:@"정리 중 %lu/%lu", (unsigned long)index, (unsigned long)items.count]; });
            @try {
                if ([action isEqual:@"server"]) { if ([each[@"list"] isEqual:kListServerOnly]) [self.engine receiveNewServerDocument:target]; else [self.engine takeServer:target]; }
                else if ([action isEqual:@"mac"]) [self.engine takeMac:target];
                else if ([action isEqual:@"trash"]) [self.engine trashOnServer:target];
                else if ([action isEqual:@"trashMac"]) [self.engine acceptServerTrash:target];
                else if ([action isEqual:@"untrash"]) [self.engine untrashOnServer:target];
                else if ([action isEqual:@"image"]) { [self.engine fetchImage:each[@"item"]]; [images addObject:each[@"path"]]; }
                else if ([action isEqual:@"removeNumbered"]) [self.engine removeNumbered:each[@"item"]];
                else if ([action isEqual:@"import"]) {
                    NSDictionary *result = [self.engine importExternal:each[@"item"]];
                    if ([result[@"missing"] count]) [failures addObject:[NSString stringWithFormat:@"%@: 원본 그림이 없어 건너뜀 · %@", target.lastPathComponent, [result[@"missing"] componentsJoinedByString:@", "]]];
                    else if ([result[@"copied"] integerValue] && ![result[@"uploaded"] boolValue]) [failures addObject:[NSString stringWithFormat:@"%@: Mac 문서만 바꿨습니다. 서버와 아직 맞춰 보지 않은 문서라 ‘같은 이름, 다른 내용’에서 Mac 것 올리기로 마저 올려 주세요.", target.lastPathComponent]];
                }
            } @catch (NSException *e) { [failures addObject:[NSString stringWithFormat:@"%@: %@", target.lastPathComponent, e.reason]]; }
        }
        return @{@"failures": failures, @"images": images};
    } done:^(NSDictionary *result) {
        NSArray *failures = result[@"failures"];
        if (failures.count) [self alert:[NSString stringWithFormat:@"확인할 것 %lu개", (unsigned long)failures.count] text:[failures componentsJoinedByString:@"\n"]];
        [self revealImages:result[@"images"]];   // 받은 그림이 든 폴더를 Finder로
        // 데일리 창 비교는 정리 창을 닫을 때 한 번 한다(정리 중에는 버튼을 잠그지 않는다).
        self.organizerDirty = YES;
    }];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if (note.object == self.organizerTable) {
        [self refreshOrganizerButtons];
        NSDictionary *item = [self selectedReview];
        if (self.previewPanel.visible && ([item[@"list"] isEqual:kListImage] || [item[@"list"] isEqual:kListExternal])) [self showPreview:item];
        return;
    }
    [self showSelectedDetail];
}
// 고른 줄의 설명과 그 줄에 예약한 강제 동작
- (void)showSelectedDetail {
    NSInteger index = self.table.selectedRow;
    NSString *text = @"";
    if (index >= 0 && index < (NSInteger)self.rows.count) {
        NSDictionary *row = self.rows[index]; NSMutableArray *labels = [NSMutableArray array];
        for (NSDictionary *item in self.reservations) if ([item[@"key"] isEqual:row[@"key"]]) [labels addObject:item[@"label"]];
        text = DetailText(row);
        if (labels.count) text = [NSString stringWithFormat:@"%@%@예약한 강제 동작([적용] 때 실행): %@", text, text.length ? @"\n" : @"", [labels componentsJoinedByString:@", "]];
    }
    self.detailLabel.string = text;
    self.detailLabel.textColor = NSColor.secondaryLabelColor; self.detailLabel.font = [NSFont systemFontOfSize:11];
}

#pragma mark - 메뉴 막대·설정

- (void)buildStatusItem {
    self.statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.title = @"예배온";
    // 메뉴 막대 아이콘: 지금 상태 한 줄, 창 열기, Studio 열기, 업데이트(새 버전이 있을 때만 설치)·버전, 종료. 비교·정리·설정은 창과 「도구」 메뉴에 있다.
    NSMenu *menu = [NSMenu new];
    self.statusLineItem = [menu addItemWithTitle:@"확인 전" action:nil keyEquivalent:@""]; self.statusLineItem.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"예배온 Sync 2 창 열기" action:@selector(showWindow:) keyEquivalent:@""];
    [menu addItemWithTitle:@"예배온 Studio 열기" action:@selector(openStudio:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    self.statusUpdateItem = [menu addItemWithTitle:@"새 버전 설치…" action:@selector(installUpdate:) keyEquivalent:@""]; self.statusUpdateItem.hidden = YES;
    [menu addItemWithTitle:@"업데이트 확인" action:@selector(checkUpdateNow:) keyEquivalent:@""];
    NSMenuItem *version = [menu addItemWithTitle:[NSString stringWithFormat:@"버전: 빌드 %ld", (long)[YB2Update currentBuild]] action:nil keyEquivalent:@""]; version.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"예배온 Sync 2 종료" action:@selector(terminate:) keyEquivalent:@""];
    for (NSMenuItem *item in menu.itemArray) if (item.action != @selector(terminate:)) item.target = self;
    self.statusItem.menu = menu;
}
- (void)showWindow:(id)sender { [self.window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; }
- (void)toggleResident:(id)sender {
    [NSUserDefaults.standardUserDefaults setBool:!self.resident forKey:kResidentKey];
    if (self.resident) [self residentTick];
}
- (NSString *)agentPath { return [NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/LaunchAgents/%@.plist", kAgentLabel]]; }
// 로그인 항목: ~/Library/LaunchAgents의 plist. 10.13에서 도우미 앱 없이 된다. 다음 로그인부터 적용된다.
// 다운로드 폴더 등에서 바로 연 앱은 macOS가 임시 위치(AppTranslocation)에서 실행한다. 그 경로는 재부팅하면 사라진다.
static BOOL Translocated(void) { return [NSBundle.mainBundle.bundlePath containsString:@"/AppTranslocation/"]; }
- (BOOL)writeLoginAgent {
    NSDictionary *agent = @{@"Label": kAgentLabel, @"ProgramArguments": @[@"/usr/bin/open", @"-g", NSBundle.mainBundle.bundlePath], @"RunAtLoad": @YES};
    [NSFileManager.defaultManager createDirectoryAtPath:self.agentPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    return [agent writeToFile:self.agentPath atomically:YES];
}
- (void)toggleLoginItem:(id)sender {
    NSString *path = self.agentPath;
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) { [NSFileManager.defaultManager removeItemAtPath:path error:NULL]; return; }
    if (Translocated()) { [self alert:@"응용 프로그램 폴더로 옮긴 뒤 켜 주세요" text:@"지금 앱은 macOS가 임시 위치에서 실행하고 있어서, 다음 로그인 때 찾지 못합니다. 앱을 응용 프로그램 폴더로 옮기고 거기서 연 다음 다시 켜 주세요."]; return; }
    if (![self writeLoginAgent]) [self alert:@"로그인 시 실행을 설정하지 못했습니다" text:path];
}
// 켜져 있는데 적힌 앱 경로가 지금 앱과 다르면(앱을 옮겼거나 바꿈) 지금 경로로 고친다.
- (void)repairLoginAgent {
    NSDictionary *agent = [NSDictionary dictionaryWithContentsOfFile:self.agentPath];
    if (!agent || Translocated()) return;
    NSArray *arguments = agent[@"ProgramArguments"];
    if (![arguments.lastObject isEqual:NSBundle.mainBundle.bundlePath]) [self writeLoginAgent];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(toggleResident:)) item.state = self.resident ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(toggleLoginItem:)) item.state = [NSFileManager.defaultManager fileExistsAtPath:self.agentPath] ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(toggleSupport:)) item.title = self.supportUntil ? @"원격 지원 끝내기" : @"원격 지원 시작…";
    if (item.action == @selector(compareNow:)) return !self.busy;
    return YES;
}

#pragma mark - 설정 변경

- (void)chooseRoot:(id)sender {
    if (self.busy) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel]; panel.canChooseDirectories = YES; panel.canChooseFiles = NO; panel.allowsMultipleSelection = NO;
    panel.message = @"ProPresenter 문서 폴더를 고르세요"; panel.directoryURL = [NSURL fileURLWithPath:self.root];
    if ([panel runModal] != NSModalResponseOK) return;
    [NSUserDefaults.standardUserDefaults setObject:panel.URL.path forKey:kRootKey];
    [self rebuildEngine]; [self compareNow:nil];
}
- (void)choosePlaylist:(id)sender {
    if (self.busy) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel]; panel.canChooseDirectories = NO; panel.canChooseFiles = YES; panel.allowsMultipleSelection = NO;
    panel.allowedFileTypes = @[@"pro6pl"]; panel.message = @"기본 .pro6pl 파일을 고르세요"; panel.directoryURL = self.playlistURL.URLByDeletingLastPathComponent;
    if ([panel runModal] != NSModalResponseOK) return;
    [NSUserDefaults.standardUserDefaults setObject:panel.URL.path forKey:kPlaylistKey];
    [self rebuildEngine]; [self compareNow:nil];
}
- (void)openBackups:(id)sender {
    NSString *path = [self.profile stringByAppendingPathComponent:@"backups"];
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    [NSWorkspace.sharedWorkspace openFile:path];
}

#pragma mark - 표

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return table == self.organizerTable ? self.organizerRows.count : self.rows.count; }
static NSString *StatusText(NSDictionary *row) {
    NSString *status = row[@"status"];
    if ([status isEqual:@"hold"]) return [@"보류 · " stringByAppendingString:row[@"reason"] ?: @""];
    if ([status isEqual:@"same"]) return @"같음";
    if ([status isEqual:@"archived"]) return row[@"reason"] ?: @"서버에서 보관됨";
    if ([status isEqual:@"trash"]) return @"서버 휴지통에 넣음 · 적용하면 Mac 재생목록에서 뺌";
    if (row[@"batch"]) {   // 일괄 작업 묶음
        NSMutableArray *parts = [NSMutableArray array];
        NSUInteger overwrite = [row[@"overwritten"] count], plain = [row[@"documents"] count] - MIN([row[@"documents"] count], overwrite);
        if (plain) [parts addObject:[NSString stringWithFormat:@"받기 %lu", (unsigned long)plain]];
        if (overwrite) [parts addObject:[NSString stringWithFormat:@"Mac 문서 덮기 %lu", (unsigned long)overwrite]];
        if ([row[@"images"] count]) [parts addObject:[NSString stringWithFormat:@"그림 %lu", (unsigned long)[row[@"images"] count]]];
        NSUInteger done = [row[@"batch"][@"applied"] unsignedIntegerValue], skipped = [row[@"batch"][@"skipped"] unsignedIntegerValue];
        if (done) [parts addObject:[NSString stringWithFormat:@"이미 받음 %lu", (unsigned long)done]];
        if (skipped) [parts addObject:[NSString stringWithFormat:@"건너뜀 %lu", (unsigned long)skipped]];
        NSDictionary *prefetch = row[@"prefetch"];
        if (prefetch) {
            NSUInteger total = [prefetch[@"total"] unsignedIntegerValue], ready = [prefetch[@"ready"] unsignedIntegerValue], failed = [prefetch[@"failed"] unsignedIntegerValue];
            if (failed) [parts insertObject:[NSString stringWithFormat:@"미리 받지 못함 %lu(PP6 닫은 뒤 다시)", (unsigned long)failed] atIndex:0];
            [parts insertObject:ready >= total ? @"받아 둠 · PP6 닫으면 적용" : [NSString stringWithFormat:@"미리 받는 중 %lu/%lu", (unsigned long)ready, (unsigned long)total] atIndex:0];
        }
        return [parts componentsJoinedByString:@" · "];
    }
    if ([status isEqual:@"macNew"]) return [row[@"macNewDocuments"] count] ? [NSString stringWithFormat:@"Mac에서 만든 예배 · 서버에 추가 · 새 문서 %lu", (unsigned long)[row[@"macNewDocuments"] count]] : @"Mac에서 만든 예배 · 서버에 추가";
    if ([status isEqual:@"actions"]) {
        NSMutableArray *parts = [NSMutableArray array];
        if ([row[@"renames"] count]) [parts addObject:[NSString stringWithFormat:@"이름 바꾸기 %lu", (unsigned long)[row[@"renames"] count]]];
        if ([row[@"trashes"] count]) [parts addObject:[NSString stringWithFormat:@"휴지통으로 %lu", (unsigned long)[row[@"trashes"] count]]];
        if ([row[@"imageTrashes"] count]) [parts addObject:[NSString stringWithFormat:@"그림 휴지통으로 %lu", (unsigned long)[row[@"imageTrashes"] count]]];
        if ([row[@"actionHolds"] count]) [parts addObject:[NSString stringWithFormat:@"확인 필요 %lu(정리 창)", (unsigned long)[row[@"actionHolds"] count]]];
        return [parts componentsJoinedByString:@" · "];
    }
    if ([status isEqual:@"mac"]) {
        NSMutableArray *up = [NSMutableArray array];
        if ([row[@"macRenamed"] boolValue]) [up addObject:@"이름"];
        if ([row[@"macOnlyOrder"] boolValue] && ![row[@"macRenamed"] boolValue]) [up addObject:@"순서"];
        if ([row[@"macOnlyDocuments"] count]) [up addObject:[NSString stringWithFormat:@"문서 %lu", (unsigned long)[row[@"macOnlyDocuments"] count]]];
        if ([row[@"usageOnly"] count]) [up addObject:[NSString stringWithFormat:@"사용일 %lu", (unsigned long)[row[@"usageOnly"] count]]];
        if ([row[@"macNewDocuments"] count]) [up addObject:[NSString stringWithFormat:@"새 문서 %lu", (unsigned long)[row[@"macNewDocuments"] count]]];
        NSString *text = [@"Mac에서 바뀜 · 올리기: " stringByAppendingString:[up componentsJoinedByString:@" · "]];
        return [row[@"images"] count] ? [text stringByAppendingFormat:@" · 이미지 %lu개 받기", (unsigned long)[row[@"images"] count]] : text;
    }
    // 받을 줄: 짧은 표시. 자세한 설명은 줄을 누르면 표 아래에 나온다(DetailText).
    NSMutableArray *parts = [NSMutableArray array];
    NSUInteger both = 0, unknown = 0;
    for (NSString *path in row[@"macChangedDocuments"]) { if ([row[@"macChangedReasons"][path] isEqual:@"technical"]) unknown++; else both++; }
    NSUInteger plain = [row[@"documents"] count] - MIN([row[@"documents"] count], both + unknown);
    if ([row[@"macDeleted"] boolValue]) [parts addObject:@"Mac에서 지운 예배"];
    else if ([row[@"serverNew"] boolValue]) [parts addObject:@"서버에 새로 생김"];
    else if ([row[@"orderChanged"] boolValue]) [parts addObject:row[@"renamedFrom"] ? @"이름·순서" : @"순서"];
    if (plain) [parts addObject:[NSString stringWithFormat:@"받기 %lu", (unsigned long)plain]];
    if ([row[@"macOnlyDocuments"] count]) [parts addObject:[NSString stringWithFormat:@"올리기 %lu", (unsigned long)[row[@"macOnlyDocuments"] count]]];
    if ([row[@"macNewDocuments"] count]) [parts addObject:[NSString stringWithFormat:@"새 문서 %lu", (unsigned long)[row[@"macNewDocuments"] count]]];
    if (both) [parts addObject:[NSString stringWithFormat:@"양쪽 수정 %lu", (unsigned long)both]];
    if (unknown) [parts addObject:NoHistoryOnly(row) ? [NSString stringWithFormat:@"이력 없음 %lu · 정리 창에서 정하기", (unsigned long)unknown] : [NSString stringWithFormat:@"이력 없음 %lu", (unsigned long)unknown]];
    if ([row[@"revertedOrder"] boolValue] || [row[@"revertedDocuments"] count]) [parts addObject:@"되돌림 다시 적용"];
    if ([row[@"images"] count]) [parts addObject:[NSString stringWithFormat:@"이미지 %lu", (unsigned long)[row[@"images"] count]]];
    return [parts componentsJoinedByString:@" · "];
}
// 마우스를 올렸을 때 보이는 자세한 설명
// 줄을 고르면 표 아래에 보이는 설명: 할 일마다 한 줄, 문서 이름을 모두 적는다.
static NSString *Names(NSArray *paths) {
    NSMutableArray *names = [NSMutableArray array];
    for (id item in paths) { NSString *path = [item isKindOfClass:NSDictionary.class] ? item[@"path"] : item; if ([path isKindOfClass:NSString.class]) [names addObject:path.stringByDeletingPathExtension]; }
    return [names componentsJoinedByString:@", "];
}
static NSString *ImageNames(NSArray *images) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSDictionary *image in images) [names addObject:[image[@"path"] lastPathComponent] ?: @""];
    return [names componentsJoinedByString:@", "];
}
static NSString *DetailText(NSDictionary *row) {
    NSString *status = row[@"status"];
    NSMutableArray *lines = [NSMutableArray array];
    if ([status isEqual:@"mac"]) {
        if ([row[@"macRenamed"] boolValue]) [lines addObject:[NSString stringWithFormat:@"예배 이름 올리기: ‘%@’", row[@"localName"] ?: row[@"name"]]];
        else if ([row[@"macOnlyOrder"] boolValue]) [lines addObject:@"순서 올리기: Mac에서 바꾼 순서를 서버에 올립니다."];
        if ([row[@"macOnlyDocuments"] count]) [lines addObject:[@"문서 올리기(Mac에서만 고침): " stringByAppendingString:Names(row[@"macOnlyDocuments"])]];
        if ([row[@"usageOnly"] count]) [lines addObject:[@"사용일만 알리기(내용 같음): " stringByAppendingString:Names(row[@"usageOnly"])]];
        if ([row[@"macNewDocuments"] count]) [lines addObject:[@"새 문서 올리기(서버에 없음): " stringByAppendingString:Names(row[@"macNewDocuments"])]];
        if ([row[@"images"] count]) [lines addObject:[@"이미지 받기: " stringByAppendingString:ImageNames(row[@"images"])]];
        if ([row[@"missingServer"] unsignedIntegerValue]) [lines addObject:[NSString stringWithFormat:@"서버에 원본 없는 문서 %@개는 Mac 파일 그대로", row[@"missingServer"]]];
        return [lines componentsJoinedByString:@"\n"];
    }
    if ([status isEqual:@"actions"]) {
        NSMutableArray *renames = [NSMutableArray array];
        for (NSDictionary *item in row[@"renames"]) [renames addObject:[NSString stringWithFormat:@"%@ → %@", [item[@"from"] stringByDeletingPathExtension], [item[@"to"] stringByDeletingPathExtension]]];
        if (renames.count) [lines addObject:[@"이름 바꾸기: " stringByAppendingString:[renames componentsJoinedByString:@", "]]];
        if ([row[@"trashes"] count]) [lines addObject:[@"macOS 휴지통으로: " stringByAppendingString:Names(row[@"trashes"])]];
        if ([row[@"imageTrashes"] count]) {   // 서버가 고아 이미지로 정리한 그림(파일 이름만)
            NSMutableArray *names = [NSMutableArray array]; for (NSDictionary *item in row[@"imageTrashes"]) [names addObject:[item[@"path"] lastPathComponent]];
            [lines addObject:[@"그림을 macOS 휴지통으로(서버에서 쓰지 않음): " stringByAppendingString:[names componentsJoinedByString:@", "]]];
        }
        if ([row[@"actionHolds"] count]) [lines addObject:[@"확인 필요(정리 창): " stringByAppendingString:Names(row[@"actionHolds"])]];
        if ([row[@"bulk"] boolValue]) [lines insertObject:@"급하지 않은 정리라 기본으로 체크하지 않습니다. 체크하면 [적용] 때 함께 합니다(많으면 오래 걸림). PP6를 닫아야 합니다." atIndex:0];
        return [lines componentsJoinedByString:@"\n"];
    }
    if ([status isEqual:@"macNew"] && [row[@"macNewDocuments"] count]) return [NSString stringWithFormat:@"%@\n새 문서 올리기(서버에 없음): %@", StatusText(row), Names(row[@"macNewDocuments"])];
    if (row[@"batch"] && [status isEqual:@"receive"]) {
        [lines addObject:@"집 PC 도구로 만든 일괄 작업입니다. 기본으로 체크하지 않습니다. 체크하면 [적용] 때 서버 것을 받습니다(많으면 오래 걸림). PP6를 닫아야 합니다."];
        NSMutableArray *receive = [NSMutableArray array];
        for (NSDictionary *doc in row[@"documents"]) if (![row[@"overwritten"] containsObject:doc[@"path"]]) [receive addObject:doc[@"path"]];
        if (receive.count) [lines addObject:[@"받기: " stringByAppendingString:Names(receive)]];
        if ([row[@"overwritten"] count]) [lines addObject:[@"Mac 문서 덮기(Mac 것은 백업 폴더에, 받은 뒤 고친 것은 서버 보관본에도): " stringByAppendingString:Names(row[@"overwritten"])]];
        if ([row[@"images"] count]) [lines addObject:[@"그림 받기: " stringByAppendingString:ImageNames(row[@"images"])]];
        return [lines componentsJoinedByString:@"\n"];
    }
    if (![status isEqual:@"receive"]) return StatusText(row);
    if ([row[@"macDeleted"] boolValue]) [lines addObject:@"Mac에서 지운 예배입니다. 체크하면 서버 것을 다시 받습니다."];
    else if ([row[@"serverNew"] boolValue]) [lines addObject:@"서버에 새로 생긴 예배입니다."];
    else if ([row[@"orderChanged"] boolValue]) [lines addObject:[row[@"macOrderChanged"] boolValue] ? @"순서: 서버 것을 받습니다. Mac 순서는 서버 보관본에 남깁니다." : @"순서: 서버 것을 받습니다."];
    if (row[@"renamedFrom"]) [lines addObject:[NSString stringWithFormat:@"이름: ‘%@’ → 서버 이름", row[@"renamedFrom"]]];
    NSMutableArray *receive = [NSMutableArray array], *unknown = [NSMutableArray array], *both = [NSMutableArray array];
    for (NSDictionary *doc in row[@"documents"]) if (![row[@"macChangedDocuments"] containsObject:doc[@"path"]]) [receive addObject:doc[@"path"]];
    for (NSString *path in row[@"macChangedDocuments"]) [[row[@"macChangedReasons"][path] isEqual:@"technical"] ? unknown : both addObject:path];
    if (receive.count) [lines addObject:[@"받기: " stringByAppendingString:Names(receive)]];
    if (both.count) [lines addObject:[@"양쪽 수정(서버 것 받기, Mac 것은 서버 보관본·백업에): " stringByAppendingString:Names(both)]];
    if (unknown.count) [lines addObject:[@"이력 없음(Mac 파일 그대로, 정리 창에서 정하기): " stringByAppendingString:Names(unknown)]];
    if ([row[@"macOnlyDocuments"] count]) [lines addObject:[@"올리기(Mac에서만 고침): " stringByAppendingString:Names(row[@"macOnlyDocuments"])]];
    if ([row[@"macNewDocuments"] count]) [lines addObject:[@"새 문서 올리기(서버에 없음): " stringByAppendingString:Names(row[@"macNewDocuments"])]];
    if ([row[@"explicitlyDeletedDocuments"] count]) [lines addObject:[@"Mac에서 지워 다시 받지 않는 문서: " stringByAppendingString:Names(row[@"explicitlyDeletedDocuments"])]];
    if ([row[@"macDeletedDocuments"] count]) [lines addObject:[@"Mac에서 지운 문서(적용하면 다시 받음): " stringByAppendingString:Names(row[@"macDeletedDocuments"])]];
    if ([row[@"images"] count]) [lines addObject:[@"이미지 받기: " stringByAppendingString:ImageNames(row[@"images"])]];
    if ([row[@"missingServer"] unsignedIntegerValue]) [lines addObject:[NSString stringWithFormat:@"서버에 원본 없는 문서 %@개는 Mac 파일 그대로", row[@"missingServer"]]];
    if ([row[@"missingLocal"] count]) [lines addObject:[@"Mac에도 없는 문서: " stringByAppendingString:Names(row[@"missingLocal"])]];
    return [lines componentsJoinedByString:@"\n"];
}
- (NSString *)tableView:(NSTableView *)table toolTipForCell:(NSCell *)cell rect:(NSRectPointer)rect tableColumn:(NSTableColumn *)column row:(NSInteger)index mouseLocation:(NSPoint)point {
    if (table == self.organizerTable) { NSDictionary *item = self.organizerRows[index]; return [NSString stringWithFormat:@"%@\n%@", item[@"title"] ?: @"", item[@"detail"] ?: @""]; }
    return DetailText(self.rows[index]);
}
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    if (table == self.organizerTable) return self.organizerRows[index][column.identifier] ?: @"";
    NSDictionary *row = self.rows[index]; NSString *identifier = column.identifier;
    if ([identifier isEqual:@"checked"]) return row[@"checked"];
    if ([identifier isEqual:@"name"]) return row[@"name"];
    if ([identifier isEqual:@"status"]) {
        NSUInteger reserved = 0; for (NSDictionary *item in self.reservations) if ([item[@"key"] isEqual:row[@"key"]]) reserved++;
        return reserved ? [NSString stringWithFormat:@"강제 동작 예약 %lu · %@", (unsigned long)reserved, StatusText(row)] : StatusText(row);
    }
    NSString *at = row[@"updatedAt"], *by = row[@"updatedBy"];
    return at.length ? [NSString stringWithFormat:@"%@ · %@", by ?: @"", LocalTime(at)] : @"";
}
- (void)tableView:(NSTableView *)table setObjectValue:(id)value forTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    if (table == self.organizerTable) return;
    if (self.busy || ![column.identifier isEqual:@"checked"]) return;
    NSMutableDictionary *row = self.rows[index];
    if (Checkable(row)) row[@"checked"] = @([value boolValue]);
    [self refreshApplyButton];
}
- (void)tableView:(NSTableView *)table willDisplayCell:(id)cell forTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    if (table == self.organizerTable) return;
    NSDictionary *row = self.rows[index];
    if ([column.identifier isEqual:@"checked"]) [cell setEnabled:!self.busy && Checkable(row)];
    if ([column.identifier isEqual:@"status"] && [cell isKindOfClass:NSTextFieldCell.class]) {
        NSString *status = row[@"status"];
        // 우클릭·포커스 이동으로 선택 바탕이 밝아질 수 있으므로 실제 셀 바탕 스타일에 맞춘다.
        if ([table isRowSelected:index]) { [cell setTextColor:[cell backgroundStyle] == NSBackgroundStyleDark ? NSColor.alternateSelectedControlTextColor : NSColor.controlTextColor]; return; }
        [cell setTextColor:Checkable(row) && !NoHistoryOnly(row) ? [NSColor colorWithCalibratedRed:0.10 green:0.35 blue:0.75 alpha:1] : [status isEqual:@"hold"] ? [NSColor colorWithCalibratedRed:0.75 green:0.35 blue:0.10 alpha:1] : NSColor.disabledControlTextColor];
    }
}
- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)index { return YES; }
// 체크 칸은 줄을 고르지 않아도 누를 수 있어야 한다.
- (BOOL)tableView:(NSTableView *)table shouldTrackCell:(NSCell *)cell forTableColumn:(NSTableColumn *)column row:(NSInteger)row { return YES; }

#pragma mark - 현황·원격 지원

// 현황: 비교·작업이 끝날 때와 PP6를 켜고 끌 때 서버에 한 줄로 올린다. 내용이 같으면 한 시간에 한 번만 보낸다.
// 원격 지원: Mac 앞에서 도구 메뉴 › [원격 지원 시작…]을 누르면 60분 동안 10초마다 원격 명령을 묻는다. 지원 시간이 아니면 묻지 않는다.
// 명령은 이 창·정리 창·오른쪽 클릭 강제 동작과 같은 동작뿐이고 확인 창 없이 실행해 결과를 보고한다.
// Mac 파일을 바꾸는 명령은 PP6가 켜져 있으면 하지 않는다. 대상은 지금 비교 결과·정리 창 목록에 있는 것만 받는다.
static const NSInteger kSupportMinutes = 60;
static const NSTimeInterval kSupportPoll = 10;

static NSString *ISOText(NSDate *date) {
    static NSISO8601DateFormatter *formatter; static dispatch_once_t once;
    dispatch_once(&once, ^{ formatter = [NSISO8601DateFormatter new]; });
    return date ? [formatter stringFromDate:date] : nil;
}
static NSDate *ISODate(id text) {
    if (![text isKindOfClass:NSString.class]) return nil;
    static NSISO8601DateFormatter *plain, *fractional; static dispatch_once_t once;
    dispatch_once(&once, ^{
        plain = [NSISO8601DateFormatter new];
        fractional = [NSISO8601DateFormatter new]; fractional.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    return [fractional dateFromString:text] ?: [plain dateFromString:text];
}
static BOOL SamePath(id a, id b) {
    return [a isKindOfClass:NSString.class] && [b isKindOfClass:NSString.class] && [[a precomposedStringWithCanonicalMapping] isEqual:[b precomposedStringWithCanonicalMapping]];
}
// 원격으로 누를 수 있는 정리 창 버튼(차이 보기·웹에서 보기 빼고). 항목 하나를 골랐을 때 정리 창에 보이는 버튼과 같다.
static NSArray *RemoteActions(NSDictionary *item) {
    NSString *list = item[@"list"], *path = item[@"path"];
    if (![path isKindOfClass:NSString.class] || !path.length) return @[];
    if ([list isEqual:kListServerOnly]) return @[@"server", @"trash"];
    if ([list isEqual:kListCollision]) return @[@"server", @"mac", @"number"];
    if ([list isEqual:kListMacDeleted] && [path hasSuffix:@".pro6"]) return @[@"server", @"trash"];
    if ([list isEqual:kListImage]) return @[@"image"];
    if ([list isEqual:kListExternal]) return @[@"import"];
    if ([list isEqual:kListNumbered]) return @[@"removeNumbered"];
    if ([list isEqual:kListHold] && [path hasSuffix:@".pro6"] && [item[@"detail"] hasPrefix:@"서버 휴지통에 있음"]) return [item[@"detail"] rangeOfString:@"예배가 아직 씀"].location != NSNotFound ? @[@"untrash"] : @[@"trashMac", @"untrash"];
    return @[];
}
static NSString *RemoteLabel(NSDictionary *command) {
    NSString *action = command[@"action"]; NSDictionary *args = [command[@"args"] isKindOfClass:NSDictionary.class] ? command[@"args"] : @{};
    NSString *path = [args[@"path"] isKindOfClass:NSString.class] ? [args[@"path"] stringByDeletingPathExtension] : @"";
    if ([action isEqual:@"check"]) return @"다시 비교";
    if ([action isEqual:@"fullCheck"]) return @"전체 확인";
    if ([action isEqual:@"undo"]) return @"마지막 적용 되돌리기";
    if ([action isEqual:@"apply"]) return @"적용";
    if ([action isEqual:@"organizer"]) return [@"정리 · " stringByAppendingString:path];
    if ([action isEqual:@"force"]) return [@"강제 동작 · " stringByAppendingString:path];
    if ([action isEqual:@"message"]) return @"안내";
    return [action isKindOfClass:NSString.class] ? action : @"알 수 없는 명령";
}

#pragma mark - 그림 보기

static NSString *Bytes(unsigned long long bytes) { return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile]; }
- (void)buildPreview {
    self.previewPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 420) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow backing:NSBackingStoreBuffered defer:NO];
    self.previewPanel.title = @"그림 보기"; self.previewPanel.releasedWhenClosed = NO; self.previewPanel.floatingPanel = YES; self.previewPanel.becomesKeyOnlyIfNeeded = YES;
    NSView *content = self.previewPanel.contentView;
    self.previewImage = [[NSImageView alloc] initWithFrame:NSMakeRect(12, 44, 536, 364)];
    self.previewImage.imageScaling = NSImageScaleProportionallyDown; self.previewImage.imageFrameStyle = NSImageFrameGrayBezel; self.previewImage.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.previewLabel = Label(@"", NSMakeRect(12, 12, 536, 26), 11); self.previewLabel.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    self.previewLabel.lineBreakMode = NSLineBreakByTruncatingMiddle; self.previewLabel.selectable = YES;
    [content addSubview:self.previewImage]; [content addSubview:self.previewLabel];
    self.previewCache = [NSCache new]; self.previewCache.countLimit = 30;
    if (self.organizer) { NSRect o = self.organizer.frame; [self.previewPanel setFrameTopLeftPoint:NSMakePoint(NSMaxX(o) + 8, NSMaxY(o))]; } else [self.previewPanel center];
}
// 이미지 보충: 서버 원본(누를 때·고를 때만 받는다, 받은 것은 30개까지 기억). 외부 참조: 이 Mac의 첫 그림 파일.
- (void)showPreview:(NSDictionary *)item {
    if (!self.previewPanel) [self buildPreview];
    BOOL local = [item[@"list"] isEqual:kListExternal];
    NSString *path = local ? [item[@"item"][@"references"] firstObject] : item[@"path"], *sha = local ? nil : item[@"item"][@"sha"];
    NSString *key = local ? path : sha;
    if (!key.length) { self.previewImage.image = nil; self.previewLabel.stringValue = @"그림 정보가 없습니다."; [self.previewPanel orderFront:nil]; return; }
    self.previewKey = key; self.previewPanel.title = path.lastPathComponent ?: @"그림 보기";
    [self.previewPanel orderFront:nil];
    NSImage *cached = [self.previewCache objectForKey:key];
    if (cached) { self.previewImage.image = cached; self.previewLabel.stringValue = [NSString stringWithFormat:@"%@ · %.0f×%.0f", path, cached.size.width, cached.size.height]; return; }
    self.previewImage.image = nil; self.previewLabel.stringValue = local ? path : [@"서버에서 받는 중 · " stringByAppendingString:path];
    YB2Engine *engine = self.engine;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = nil; NSString *failure = nil;
        @try { data = local ? [NSData dataWithContentsOfFile:path] : [engine serverImage:sha]; if (!data) failure = @"파일을 읽지 못했습니다."; }
        @catch (NSException *e) { failure = e.reason ?: @"받지 못했습니다."; }
        NSImage *image = data ? [[NSImage alloc] initWithData:data] : nil;
        if (data && !image) failure = @"이 Mac이 열 수 없는 그림 형식입니다.";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (image) [self.previewCache setObject:image forKey:key];
            if (![self.previewKey isEqual:key]) return;   // 그사이 다른 줄을 골랐다
            self.previewImage.image = image;
            self.previewLabel.stringValue = image ? [NSString stringWithFormat:@"%@ · %.0f×%.0f · %@", path, image.size.width, image.size.height, Bytes(data.length)] : [NSString stringWithFormat:@"%@ · %@", path, failure];
        });
    });
}

#pragma mark - 백업 정리·점검 목록 복사

// 백업 회차 수와 크기는 정리 창을 열 때와 적용·정리 뒤에만 센다(주기적으로 세지 않는다).
- (void)countBackups {
    if (!self.organizer || !self.engine) return;
    YB2Engine *engine = self.engine;
    dispatch_async(self.work, ^{
        NSDictionary *info = [engine backupSummary];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (engine != self.engine) return;
            self.backupInfo = info;
            NSUInteger count = [info[@"count"] unsignedIntegerValue];
            self.backupLabel.stringValue = count ? [NSString stringWithFormat:@"백업 %lu회 · %@%@", (unsigned long)count, Bytes([info[@"bytes"] unsignedLongLongValue]), [info[@"keep"] length] ? @" · 가장 최근 적용 회차는 되돌리기에 쓰여 남깁니다" : @""] : @"백업 없음";
            [self refreshOrganizerButtons];
        });
    });
}
- (void)cleanBackups:(id)sender {
    if (self.busy || self.checking || YBPresenterRunning() || !self.backupInfo) return;
    NSDictionary *info = self.backupInfo;
    NSUInteger keep = [info[@"keep"] length] ? 1 : 0, moving = [info[@"count"] unsignedIntegerValue] - keep;
    if (!moving) return;
    NSAlert *confirm = [NSAlert new]; confirm.messageText = @"백업을 정리할까요?";
    confirm.informativeText = [NSString stringWithFormat:@"%@%lu회(%@)를 macOS 휴지통으로 옮길까요?\n\n휴지통을 비우기 전까지는 Finder에서 되살릴 수 있습니다.", keep ? @"가장 최근 적용 회차(마지막 적용 되돌리기에 쓰임)만 남기고 " : @"", (unsigned long)moving, Bytes([info[@"bytes"] unsignedLongLongValue] - [info[@"keepBytes"] unsignedLongLongValue])];
    [confirm addButtonWithTitle:@"휴지통으로"]; [confirm addButtonWithTitle:@"취소"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    [self runOrganizer:@"백업 정리 중" task:^id{ return [self.engine trashBackupsKeepingLastApply]; } done:^(NSDictionary *result) {
        NSString *text = [NSString stringWithFormat:@"백업 %@회(%@)를 휴지통으로 옮겼습니다.", result[@"moved"], Bytes([result[@"bytes"] unsignedLongLongValue])];
        if ([result[@"failed"] count]) text = [text stringByAppendingFormat:@"\n옮기지 못함: %@", [result[@"failed"] componentsJoinedByString:@", "]];
        [self note:text]; [self alert:@"백업 정리" text:text];
    }];
}
// 정리 창 목록을 글로: 서버가 Mac 쪽 사실에 서버 상태를 더해 만든다. 서버에 닿지 않으면 Mac 쪽 내용만 복사한다.
- (void)copyReview:(id)sender {
    if (self.copyingReview) return;
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *each in [self reviewItems]) {
        NSMutableDictionary *item = [@{@"list": each[@"list"] ?: @"", @"title": each[@"title"] ?: @"", @"path": each[@"path"] ?: @"", @"detail": each[@"detail"] ?: @"", @"actions": RemoteActions(each)} mutableCopy];
        if ([each[@"item"][@"references"] isKindOfClass:NSArray.class]) item[@"references"] = each[@"item"][@"references"];
        [items addObject:item];
    }
    NSDictionary *report = [self statusReport:YES];
    NSMutableDictionary *status = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"build", @"summary", @"presenter", @"busy", @"fullCheckAt", @"lastApplyAt", @"error"]) if (report[key]) status[key] = report[key];
    self.copyingReview = YES; [self refreshOrganizerButtons]; self.organizerStatus.stringValue = @"점검 목록을 만드는 중";
    YB2Engine *engine = self.engine;
    // 영수증을 읽으므로 다른 엔진 작업과 같은 작업 큐에서 돈다.
    dispatch_async(self.work, ^{
        NSString *text = nil, *failure = nil;
        @try { text = [engine reviewReport:items rows:report[@"rows"] status:status]; }
        @catch (NSException *e) {
            failure = e.reason ?: @"서버에 닿지 않음";
            NSMutableString *local = [NSMutableString stringWithFormat:@"# 예배온 Sync 점검 목록 (Mac 쪽만, 서버 상태 없음: %@)\n\nClaude에게: 저장소 m1r4d0r/yebaeon의 docs/guides/sync-review.md 기준으로 항목마다 추천 처리를 제안해 주세요.\n\n%@\n", failure, status[@"summary"] ?: @""];
            for (NSDictionary *item in items) {
                [local appendFormat:@"\n- [%@] %@%@", item[@"list"], item[@"title"], [item[@"detail"] length] ? [@" · " stringByAppendingString:item[@"detail"]] : @""];
                NSDictionary *facts = [engine macFacts:item[@"path"]];
                if (facts) [local appendFormat:@"\n  Mac: %@ · %@ · sha %@ · 영수증 기준 v%@", [facts[@"exists"] boolValue] ? @"파일 있음" : @"파일 없음", facts[@"size"] ? Bytes([facts[@"size"] unsignedLongLongValue]) : @"-", [facts[@"sha256"] length] >= 8 ? [facts[@"sha256"] substringToIndex:8] : @"-", facts[@"ledger"][@"version"] ?: @"?"];
            }
            text = [local stringByAppendingString:@"\n"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.copyingReview = NO;
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
            self.organizerStatus.stringValue = failure ? [@"서버에 닿지 않아 Mac 쪽 목록만 복사했습니다 · " stringByAppendingString:failure] : [NSString stringWithFormat:@"점검 목록 %lu개를 복사했습니다. Claude에게 붙여 넣어 보내세요.", (unsigned long)items.count];
            [self note:self.organizerStatus.stringValue];
            [self refreshOrganizerButtons];
        });
    });
}

// 엔진이 남긴 알림(치운 적용 등)을 기록 줄로 옮긴다.
- (void)takeEngineNotice {
    NSString *notice = self.engine.notice;
    if (!notice.length) return;
    self.engine.notice = nil;
    [self note:notice];
}
- (void)note:(NSString *)text {
    if (!text.length) return;
    if (!self.recentLog) self.recentLog = [NSMutableArray array];
    NSString *time = [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
    NSString *line = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] stringByReplacingOccurrencesOfString:@"\n" withString:@" · "];
    [self.recentLog addObject:[NSString stringWithFormat:@"%@ %@", time, line.length > 300 ? [line substringToIndex:300] : line]];
    while (self.recentLog.count > 30) [self.recentLog removeObjectAtIndex:0];
    [self scheduleStatus];
}
// compact: 서버 한도(64KB)를 넘을 때 문서 목록·기록을 줄인다.
- (NSDictionary *)statusReport:(BOOL)compact {
    BOOL support = self.supportUntil != nil && !compact;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in self.rows) {
        if (rows.count >= 80) break;
        NSString *status = row[@"status"] ?: @"";
        NSMutableDictionary *item = [@{@"node": row[@"key"] ?: @"", @"name": row[@"name"] ?: @"", @"status": status, @"text": StatusText(row) ?: @""} mutableCopy];
        if ([row[@"updatedAt"] length]) { item[@"updatedAt"] = row[@"updatedAt"]; item[@"updatedBy"] = row[@"updatedBy"] ?: @""; }
        if (![status isEqual:@"same"]) {
            if (!compact) item[@"detail"] = DetailText(row) ?: @"";
            item[@"applicable"] = @(Checkable(row) && !NoHistoryOnly(row) && [row[@"key"] length] > 0);
            item[@"changesMac"] = @(ChangesMac(row));
            if ([row[@"bulk"] boolValue]) item[@"bulk"] = @YES;   // 웹 교회 Mac 창도 기본 체크하지 않는다
            if (support) {
                NSMutableArray *docs = [NSMutableArray array];
                for (NSString *path in RowDocumentPaths(row)) {
                    if (docs.count >= 40) break;
                    NSDictionary *state = [self forceState:path]; NSMutableArray *actions = [NSMutableArray array];
                    for (NSString *action in @[@"server", @"mac", @"trashServer", @"trashMac"]) if ([state[action] boolValue]) [actions addObject:action];
                    [docs addObject:@{@"path": path, @"where": DocumentComparisonLabel(row, path), @"actions": actions}];
                }
                item[@"docs"] = docs;
            }
        }
        [rows addObject:item];
    }
    NSMutableArray *review = [NSMutableArray array];
    for (NSDictionary *each in [self reviewItems]) {
        if (review.count >= (compact ? 30 : 100)) break;
        [review addObject:@{@"list": each[@"list"] ?: @"", @"title": each[@"title"] ?: @"", @"path": each[@"path"] ?: @"", @"detail": each[@"detail"] ?: @"", @"actions": RemoteActions(each)}];
    }
    NSArray *log = self.recentLog ?: @[];
    if (compact && log.count > 10) log = [log subarrayWithRange:NSMakeRange(log.count - 10, 10)];
    NSMutableDictionary *report = [@{@"build": @([YB2Update currentBuild]), @"presenter": @(YBPresenterRunning()), @"busy": @(self.busy || self.checking),
                                     @"summary": self.summary ?: @"", @"rows": rows, @"review": review, @"log": log} mutableCopy];
    if (self.pendingRelease[@"build"]) report[@"update"] = self.pendingRelease[@"build"];
    if (self.lastError.length) report[@"error"] = self.lastError;
    NSString *fullCheck = [self.engine lastFullCheck][@"at"], *lastApply = [self.engine lastApply][@"at"];
    if ([fullCheck isKindOfClass:NSString.class]) report[@"fullCheckAt"] = fullCheck;
    if ([lastApply isKindOfClass:NSString.class]) report[@"lastApplyAt"] = lastApply;
    return report;
}
- (void)scheduleStatus {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(sendStatus) object:nil];
    [self performSelector:@selector(sendStatus) withObject:nil afterDelay:2];
}
- (void)sendStatus {
    if (!self.server.deviceID || !self.window) return;
    if (self.statusSending) { [self scheduleStatus]; return; }
    NSDictionary *report = [self statusReport:NO];
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:NULL];
    if (data.length > 60000) { report = [self statusReport:YES]; data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:NULL]; }
    if (!data) return;
    NSString *hash = YBHash(data);
    if ([hash isEqual:self.statusHash] && self.statusSentAt && -self.statusSentAt.timeIntervalSinceNow < 3600) return;
    NSMutableDictionary *sent = [report mutableCopy];
    if (self.lastCycleAt) sent[@"lastCycleAt"] = ISOText(self.lastCycleAt);
    self.statusSending = YES; YB2Server *server = self.server;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL ok = NO;
        @try { [server postStatus:sent]; ok = YES; } @catch (NSException *e) { NSLog(@"status: %@", e.reason); }
        dispatch_async(dispatch_get_main_queue(), ^{ self.statusSending = NO; if (ok) { self.statusHash = hash; self.statusSentAt = NSDate.date; } });
    });
}

- (void)toggleSupport:(id)sender { if (self.supportUntil) [self endSupport:@"Mac에서 끝냄" notifyServer:YES]; else [self startSupport]; }
- (void)endSupportNow:(id)sender { [self endSupport:@"Mac에서 끝냄" notifyServer:YES]; }
- (void)startSupport {
    if (!self.server.deviceID) { [self alert:@"원격 지원을 시작할 수 없습니다" text:@"장치 열쇠로 연결된 뒤에 쓸 수 있습니다. [로그아웃] 뒤 다시 입장해 주세요."]; return; }
    NSAlert *confirm = [NSAlert new]; confirm.messageText = @"원격 지원을 시작할까요?";
    confirm.informativeText = [NSString stringWithFormat:@"%ld분 동안 관리자가 예배온 웹에서 이 Mac의 Sync를 조작할 수 있습니다: 다시 비교, 적용, 정리 창 버튼, 강제 동작, 마지막 적용 되돌리기.\n\nMac 파일을 바꾸는 일은 PP6가 켜져 있으면 하지 않습니다. 창 위에 원격 지원 상태가 보이고, 언제든 [끝내기]로 멈출 수 있습니다.", (long)kSupportMinutes];
    [confirm addButtonWithTitle:@"시작"]; [confirm addButtonWithTitle:@"취소"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;
    YB2Server *server = self.server;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *until = nil; NSException *error = nil;
        @try { until = [server openSupport:kSupportMinutes]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) { [self alert:@"원격 지원을 시작하지 못했습니다" text:error.reason]; return; }
            self.supportUntil = ISODate(until) ?: [NSDate dateWithTimeIntervalSinceNow:kSupportMinutes * 60];
            self.supportNote = @"관리자의 명령을 기다리는 중"; self.supportMessage = nil;
            if (!self.remoteQueue) self.remoteQueue = [NSMutableArray array];
            [self.supportTimer invalidate];
            self.supportTimer = [NSTimer timerWithTimeInterval:kSupportPoll target:self selector:@selector(supportTick) userInfo:nil repeats:YES];
            [NSRunLoop.mainRunLoop addTimer:self.supportTimer forMode:NSRunLoopCommonModes];   // 확인 창이 떠 있어도 묻는다
            [self note:@"원격 지원 시작"];
            [self refreshSupport]; [self showWindow:nil];
        });
    });
}
- (void)endSupport:(NSString *)reason notifyServer:(BOOL)notify {
    if (!self.supportUntil) return;
    self.supportUntil = nil; self.supportMessage = nil; [self.supportTimer invalidate]; self.supportTimer = nil;
    // 가져왔지만 아직 하지 않은 명령은 하지 않았다고 알린다.
    for (NSDictionary *command in self.remoteQueue) [self finishRemote:command state:@"rejected" message:@"원격 지원이 끝나 하지 않았습니다."];
    [self.remoteQueue removeAllObjects];
    if (notify && self.server.deviceID) {
        YB2Server *server = self.server;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @try { [server closeSupport]; } @catch (NSException *e) { NSLog(@"support close: %@", e.reason); } });
    }
    [self note:[@"원격 지원 끝 · " stringByAppendingString:reason]];
    [self refreshSupport];
}
- (void)refreshSupport {
    BOOL on = self.supportUntil != nil;
    if (on == self.supportBar.hidden) { self.supportBar.hidden = !on; [self layoutBars]; }
    long left = on ? MAX(0L, (long)ceil(self.supportUntil.timeIntervalSinceNow / 60)) : 0;
    NSString *message = self.supportMessage.length ? [@" · 관리자 안내: " stringByAppendingString:self.supportMessage] : @"";
    self.supportLabel.stringValue = on ? [NSString stringWithFormat:@"원격 지원 중 · %ld분 남음 · %@%@", left, self.supportNote ?: @"", message] : @"";
    self.supportLabel.toolTip = self.supportLabel.stringValue;
    [self refreshStatusItem];
}
- (void)supportTick {
    if (!self.supportUntil) return;
    if (self.supportUntil.timeIntervalSinceNow <= 0) { [self endSupport:@"시간이 다 됨" notifyServer:YES]; return; }
    [self refreshSupport];
    if (self.remoteQueue.count) { [self runNextRemote]; return; }
    if (self.supportPolling || self.remoteRunning || self.busy || self.checking) return;
    self.supportPolling = YES; YB2Server *server = self.server;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *result = nil; NSException *error = nil;
        @try { result = [server takeCommands]; } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.supportPolling = NO;
            NSArray *commands = [result[@"commands"] isKindOfClass:NSArray.class] ? result[@"commands"] : @[];
            if (!self.supportUntil) { for (NSDictionary *command in commands) [self finishRemote:command state:@"rejected" message:@"원격 지원이 끝나 하지 않았습니다."]; return; }
            if (error) { self.supportNote = [@"서버 확인 실패 · " stringByAppendingString:error.reason ?: @""]; [self refreshSupport]; return; }
            NSDate *until = ISODate(result[@"supportUntil"]);
            if (!until) { [self endSupport:@"웹에서 끝냄" notifyServer:NO]; return; }
            self.supportUntil = until;
            for (NSDictionary *command in commands) if ([command isKindOfClass:NSDictionary.class]) [self.remoteQueue addObject:command];
            [self runNextRemote];
        });
    });
}
- (void)finishRemote:(NSDictionary *)command state:(NSString *)state message:(NSString *)message {
    NSString *identifier = command[@"id"];
    if (![identifier isKindOfClass:NSString.class] || !self.server.deviceID) return;
    YB2Server *server = self.server;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @try { [server finishCommand:identifier state:state message:message ?: @""]; } @catch (NSException *e) { NSLog(@"remote result: %@", e.reason); }
    });
}
- (void)runNextRemote {
    if (self.remoteRunning || !self.remoteQueue.count || self.busy || self.checking || !self.supportUntil) return;
    NSDictionary *command = self.remoteQueue.firstObject; [self.remoteQueue removeObjectAtIndex:0];
    NSString *label = RemoteLabel(command);
    self.remoteRunning = YES; self.supportNote = [@"실행 중 · " stringByAppendingString:label]; [self refreshSupport];
    [self runRemote:command done:^(NSString *state, NSString *message) {
        self.remoteRunning = NO;
        NSString *verdict = [state isEqual:@"done"] ? @"완료" : [state isEqual:@"rejected"] ? @"하지 않음" : @"실패";
        NSString *first = [message componentsSeparatedByString:@"\n"].firstObject ?: @"";
        self.supportNote = [NSString stringWithFormat:@"%@ · %@%@", label, verdict, first.length ? [@" · " stringByAppendingString:first] : @""];
        [self note:[@"원격 · " stringByAppendingString:self.supportNote]];
        [self refreshSupport];
        [self finishRemote:command state:state message:message];
        if (self.remoteQueue.count) [self performSelector:@selector(runNextRemote) withObject:nil afterDelay:0.5];
    }];
}
// 작업 큐에서 돌린다. 확인·완료 창을 띄우지 않는다.
- (void)runRemoteTask:(id (^)(void))task done:(void (^)(id result, NSException *error))done {
    self.busy = YES; self.statusLabel.stringValue = @"원격 명령 실행 중";
    dispatch_async(self.work, ^{
        id result = nil; NSException *error = nil;
        @try { result = task(); } @catch (NSException *e) { error = e; }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO; self.statusLabel.stringValue = error ? error.reason : @"원격 명령 완료";
            [self refreshReview]; [self reloadOrganizer];
            done(result, error);
        });
    });
}
// 원격 명령 하나. done(state, message): state는 done · failed · rejected.
- (void)runRemote:(NSDictionary *)command done:(void (^)(NSString *state, NSString *message))done {
    NSString *action = command[@"action"]; NSDictionary *args = [command[@"args"] isKindOfClass:NSDictionary.class] ? command[@"args"] : @{};
    BOOL presenter = YBPresenterRunning();
    NSString *pp6 = @"PP6가 켜져 있어 하지 않았습니다. Mac 앞에서 PP6를 닫은 뒤 다시 보내 주세요.";
    if ([action isEqual:@"message"]) {
        NSString *text = [args[@"text"] isKindOfClass:NSString.class] ? args[@"text"] : @"";
        self.supportMessage = text; [self refreshSupport]; [self showWindow:nil]; NSBeep();
        done(@"done", @"Mac 화면에 띄웠습니다."); return;
    }
    if ([action isEqual:@"check"]) {
        [self runCycleForce:YES upload:NO completion:^(NSException *error) { done(error ? @"failed" : @"done", error ? error.reason : self.summary); }];
        return;
    }
    if ([action isEqual:@"fullCheck"]) {
        if (self.checking) { done(@"rejected", @"전체 확인이 이미 돌고 있습니다."); return; }
        [self startFullCheck];
        done(@"done", @"전체 확인을 시작했습니다. 끝나면 현황의 정리 창 목록이 바뀝니다."); return;
    }
    if ([action isEqual:@"undo"]) {
        if (presenter) { done(@"rejected", pp6); return; }
        if (![self.engine lastApply]) { done(@"rejected", @"되돌릴 적용이 없습니다."); return; }
        [self runRemoteTask:^id{ return [self.engine undoLastApply]; } done:^(NSDictionary *result, NSException *error) {
            NSMutableString *text = [NSMutableString string];
            if ([result[@"restored"] count]) [text appendFormat:@"되돌림: %@\n", [result[@"restored"] componentsJoinedByString:@", "]];
            if ([result[@"skipped"] count]) [text appendFormat:@"건너뜀: %@\n", [result[@"skipped"] componentsJoinedByString:@", "]];
            done(error ? @"failed" : @"done", error ? error.reason : text.length ? text : @"되돌렸습니다.");
            [self compareNow:nil];
        }];
        return;
    }
    if ([action isEqual:@"apply"]) {
        NSArray *nodes = [args[@"nodes"] isKindOfClass:NSArray.class] ? args[@"nodes"] : @[];
        NSMutableArray *selected = [NSMutableArray array], *missing = [nodes mutableCopy]; BOOL changesMac = NO;
        for (NSDictionary *row in self.rows) {
            if (![nodes containsObject:row[@"key"] ?: @""] || !Checkable(row) || NoHistoryOnly(row)) continue;
            [selected addObject:row]; [missing removeObject:row[@"key"]]; changesMac = changesMac || ChangesMac(row);
        }
        if (missing.count || !selected.count) { done(@"rejected", @"지금 비교 결과에서 적용할 수 없는 예배입니다(이미 같거나 정리 창에서 정할 것). [다시 비교] 뒤 현황을 새로 고쳐 주세요."); return; }
        if (changesMac && presenter) { done(@"rejected", pp6); return; }
        [self runRemoteTask:^id{ return [self.engine syncRows:selected forced:nil automatic:NO]; } done:^(NSDictionary *result, NSException *error) {
            NSString *text = error ? error.reason : Summary(result);
            done(error ? @"failed" : @"done", text.length ? text : @"바뀐 것이 없습니다.");
            [self compareNow:nil];
        }];
        return;
    }
    if ([action isEqual:@"organizer"]) {
        NSString *what = args[@"do"]; NSDictionary *item = nil;
        for (NSDictionary *each in [self reviewItems]) if (SamePath(each[@"path"], args[@"path"]) && [RemoteActions(each) containsObject:what ?: @""]) { item = each; break; }
        if (!item) { done(@"rejected", @"정리 창에 그 항목이 없거나 그 동작을 할 수 없습니다. 현황을 새로 고쳐 다시 골라 주세요."); return; }
        if (presenter && ![what isEqual:@"mac"] && ![what isEqual:@"trash"] && ![what isEqual:@"untrash"]) { done(@"rejected", pp6); return; }
        NSString *path = item[@"path"];
        [self runRemoteTask:^id{
            if ([what isEqual:@"server"]) { if ([item[@"list"] isEqual:kListServerOnly]) [self.engine receiveNewServerDocument:path]; else [self.engine takeServer:path]; }
            else if ([what isEqual:@"mac"]) [self.engine takeMac:path];
            else if ([what isEqual:@"number"]) return [self.engine keepBothNumbered:path];
            else if ([what isEqual:@"trash"]) [self.engine trashOnServer:path];
            else if ([what isEqual:@"trashMac"]) [self.engine acceptServerTrash:path];
            else if ([what isEqual:@"untrash"]) [self.engine untrashOnServer:path];
            else if ([what isEqual:@"image"]) [self.engine fetchImage:item[@"item"]];
            else if ([what isEqual:@"removeNumbered"]) [self.engine removeNumbered:item[@"item"]];
            else if ([what isEqual:@"import"]) return [self.engine importExternal:item[@"item"]];
            return @YES;
        } done:^(id result, NSException *error) {
            NSString *text = error ? error.reason : @"했습니다.";
            if (!error && [what isEqual:@"number"]) text = [NSString stringWithFormat:@"Mac 파일을 ‘%@’(으)로 올리고 원래 이름에는 서버 것을 받았습니다.", result];
            if (!error && [what isEqual:@"import"] && [result isKindOfClass:NSDictionary.class]) {
                if ([result[@"missing"] count]) text = [@"원본 그림이 없어 건너뜀: " stringByAppendingString:[result[@"missing"] componentsJoinedByString:@", "]];
                else if ([result[@"copied"] integerValue] && ![result[@"uploaded"] boolValue]) text = @"Mac 문서만 바꿨습니다. 서버와 아직 맞춰 보지 않은 문서입니다.";
            }
            done(error ? @"failed" : @"done", text);
            [self compareNow:nil];
        }];
        return;
    }
    if ([action isEqual:@"force"]) {
        NSString *what = args[@"do"], *path = nil;
        for (NSDictionary *row in self.rows) { for (NSString *each in RowDocumentPaths(row)) if (SamePath(each, args[@"path"])) { path = each; break; } if (path) break; }
        if (!path || ![@[@"server", @"mac", @"trashServer", @"trashMac"] containsObject:what ?: @""] || ![[self forceState:path][what] boolValue]) { done(@"rejected", @"데일리 창 예배에 그 문서가 없거나 그 동작을 할 수 없습니다."); return; }
        if (presenter && ([what isEqual:@"server"] || [what isEqual:@"trashMac"])) { done(@"rejected", pp6); return; }
        [self runRemoteTask:^id{
            if ([what isEqual:@"server"]) [self.engine takeServer:path];
            else if ([what isEqual:@"mac"]) [self.engine takeMac:path];
            else if ([what isEqual:@"trashServer"]) [self.engine trashOnServer:path];
            else if ([what isEqual:@"trashMac"]) [self.engine trashOnMac:path];
            return @YES;
        } done:^(id result, NSException *error) {
            done(error ? @"failed" : @"done", error ? error.reason : @"했습니다.");
            [self compareNow:nil];
        }];
        return;
    }
    done(@"rejected", @"이 버전의 Sync가 모르는 명령입니다. Sync를 업데이트해 주세요.");
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    // 작업 중이면 묻고, 강제 종료하면 하던 일을 그 자리에서 멈춘다. 받는 중이면 Mac 파일은 그대로이고,
    // 파일을 옮기던 중이면 기록(apply-journal.json)이 남아 다음 비교 때 마무리한다. 올리기는 끝난 문서까지만 서버에 있다.
    if (self.busy) {
        [NSApp activateIgnoringOtherApps:YES];
        NSAlert *ask = [NSAlert new]; ask.alertStyle = NSAlertStyleWarning;
        ask.messageText = [NSString stringWithFormat:@"작업 중입니다 · %@", self.statusLabel.stringValue];
        ask.informativeText = @"강제 종료하면 하던 일을 지금 멈춥니다. 받는 중이면 Mac 파일은 그대로이고, 파일을 옮기던 중이면 다음에 켰을 때 마무리합니다. 남은 일은 다음 비교에 다시 보입니다.";
        [ask addButtonWithTitle:@"계속 기다리기"]; [ask addButtonWithTitle:@"강제 종료"];
        if ([ask runModal] != NSAlertSecondButtonReturn) return NSTerminateCancel;
        [self note:[@"강제 종료 · " stringByAppendingString:self.statusLabel.stringValue ?: @""]];
    }
    if (self.supportUntil) {   // 앱을 끄면 지원 시간도 닫는다(종료 중이라 기다려서 보낸다)
        for (NSDictionary *command in self.remoteQueue) {
            @try { [self.server finishCommand:command[@"id"] state:@"rejected" message:@"Sync가 종료돼 하지 않았습니다."]; } @catch (NSException *e) { NSLog(@"remote result: %@", e.reason); }
        }
        [self.remoteQueue removeAllObjects]; self.supportUntil = nil;
        @try { [self.server closeSupport]; } @catch (NSException *e) { NSLog(@"support close: %@", e.reason); }
    }
    return NSTerminateNow;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return !self.resident; }
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible { [self showWindow:nil]; return YES; }
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        YB2App *delegate = [YB2App new]; app.delegate = delegate;
        [app run];
    }
    return 0;
}
