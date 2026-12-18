#import "YB2Engine.h"
#import "PP6Core.h"
#import "YB2Server.h"
#import "YBPlaylistFormat.h"
#import "YBPlaylistIO.h"

// Sync 2 엔진 통합 검사. 로컬 Worker(test-server2.mjs)가 띄운 주소를 받아 실제 API로 돈다.
static int checks = 0;
static void Check(BOOL ok, NSString *message) { checks++; YBRequire(ok, message); }
static NSData *Doc(NSString *text) { return [[NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?><RVPresentationDocument versionNumber=\"600\" category=\"예배순서\"><text>%@</text></RVPresentationDocument>", text] dataUsingEncoding:NSUTF8StringEncoding]; }
// PP6가 송출하며 루트에 남기는 사용일·사용 횟수. 나머지 바이트는 Doc()과 같다.
static NSData *DocUsed(NSString *text, NSString *used, int count) { return [[NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?><RVPresentationDocument versionNumber=\"600\" category=\"예배순서\" lastDateUsed=\"%@\" usedCount=\"%d\"><text>%@</text></RVPresentationDocument>", used, count, text] dataUsingEncoding:NSUTF8StringEncoding]; }
// 글상자 RTF가 든 문서. declaration은 앞에 붙일 XML 선언(없으면 @"").
static NSData *RTFDoc(NSString *declaration, NSArray *rtfs) {
    NSMutableString *boxes = [NSMutableString string];
    for (NSString *rtf in rtfs) [boxes appendFormat:@"<RVTextElement displayName=\"Default\"><NSString rvXMLIvarName=\"RTFData\">%@</NSString></RVTextElement>", [[rtf dataUsingEncoding:NSASCIIStringEncoding] base64EncodedStringWithOptions:0]];
    return [[NSString stringWithFormat:@"%@<RVPresentationDocument versionNumber=\"600\" category=\"예배순서\"><RVDisplaySlide UUID=\"S1\">%@</RVDisplaySlide></RVPresentationDocument>", declaration, boxes] dataUsingEncoding:NSUTF8StringEncoding];
}
static NSString *Cue(NSString *uuid, NSString *name, NSString *root) {
    return [NSString stringWithFormat:@"      <RVDocumentCue UUID=\"%@\" displayName=\"%@\" filePath=\"%@/%@.pro6\" selectedArrangementID=\"\"/>\n", uuid, name, root, name];
}
static NSData *Playlist(NSString *root, NSArray *firstNode) {
    NSMutableString *xml = [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<RVPlaylistDocument>\n  <RVPlaylistNode UUID=\"ROOT\" displayName=\"Playlists\">\n    <RVPlaylistNode UUID=\"N1\" displayName=\"1부 예배\" modifiedDate=\"2026-10-01T00:00:00Z\">\n"];
    for (NSArray *cue in firstNode) [xml appendString:Cue(cue[0], cue[1], root)];
    [xml appendString:@"    </RVPlaylistNode>\n    <RVPlaylistNode UUID=\"N2\" displayName=\"수요예배\">\n"];
    [xml appendString:Cue(@"C-W1", @"첫화면", root)];
    [xml appendString:@"    </RVPlaylistNode>\n  </RVPlaylistNode>\n</RVPlaylistDocument>\n"];
    return [xml dataUsingEncoding:NSUTF8StringEncoding];
}
static NSString *NodeXML(NSString *root, NSArray *cues) {
    NSMutableString *xml = [NSMutableString stringWithString:@"<RVPlaylistNode UUID=\"N1\" displayName=\"1부 예배\" modifiedDate=\"2026-10-01T00:00:00Z\">\n"];
    for (NSArray *cue in cues) [xml appendString:Cue(cue[0], cue[1], root)];
    [xml appendString:@"    </RVPlaylistNode>"];
    return xml;
}
static NSString *Query(NSString *value) { return [value stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"]]; }
static NSDictionary *RowNamed(NSArray *rows, NSString *name) { for (NSDictionary *row in rows) if ([row[@"name"] isEqual:name]) return row; return nil; }

int main(int argc, const char *argv[]) { @autoreleasepool {
    // 서버 sourceRoot는 /Users/… 또는 ~/… 이어야 하므로 홈 아래에 시험 폴더를 둔다.
    NSString *area = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/yebaeon-sync2-test"] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    @try {
        Check(argc == 2, @"local Worker URL required");
        NSString *origin = [NSString stringWithUTF8String:argv[1]];
        NSString *docs = [area stringByAppendingPathComponent:@"docs"], *playlistDir = [area stringByAppendingPathComponent:@"Playlists"], *profile = [area stringByAppendingPathComponent:@"profile"];
        for (NSString *dir in @[docs, playlistDir, profile]) Check([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL], @"folders");
        NSURL *playlistURL = [NSURL fileURLWithPath:[playlistDir stringByAppendingPathComponent:@"기본 .pro6pl"]];

        YB2Server *mac = [[YB2Server alloc] initWithOrigin:origin allowLocalTestServer:YES]; YBServer *web = [[YBServer alloc] initWithOrigin:origin allowLocalTestServer:YES];
        [mac login:@"교회 Mac" password:@"native-integration-only"]; [web login:@"집 웹" password:@"native-integration-only"];

        // 로컬 문서 4개. 그중 3개만 서버에 원본이 있고, '새 찬양'은 장부에만 있는 셈(서버 원본 없음).
        NSDictionary *bytes = @{@"첫화면": Doc(@"첫화면"), @"1부기도": Doc(@"기도 원본"), @"오 신실하신 주": Doc(@"찬양 1"), @"새 찬양": Doc(@"찬양 2")};
        for (NSString *name in bytes) Check([bytes[name] writeToFile:[docs stringByAppendingPathComponent:[name.decomposedStringWithCanonicalMapping stringByAppendingString:@".pro6"]] atomically:YES], @"local doc");
        NSMutableDictionary *server = [NSMutableDictionary dictionary];
        for (NSString *name in @[@"첫화면", @"1부기도", @"오 신실하신 주"]) server[name] = [mac upload:bytes[name] path:[name stringByAppendingString:@".pro6"] previous:nil];

        NSData *local = Playlist(docs, @[@[@"C-1", @"첫화면"], @[@"C-2", @"1부기도"], @[@"C-3", @"오 신실하신 주"], @[@"C-4", @"새 찬양"]]);
        Check([local writeToFile:playlistURL.path atomically:YES], @"local playlist");
        NSDictionary *registered = [mac request:[NSString stringWithFormat:@"/api/playlists?path=%@&root=%@", Query(@"기본 .pro6pl"), Query(docs)] method:@"POST" body:local headers:@{@"Content-Type": @"application/xml; charset=utf-8"}];
        NSString *libraryID = registered[@"library"][@"id"]; Check(libraryID.length > 0, @"playlist registered");

        YB2Engine *engine = [[YB2Engine alloc] initWithServer:mac root:docs playlist:playlistURL profile:profile];
        engine.presenterRunning = ^BOOL { return NO; };
        Check([engine finishInterruptedApply] == nil, @"no interrupted apply");
        NSString *journalFile = [profile stringByAppendingPathComponent:@"apply-journal.json"];
        Check([[NSJSONSerialization dataWithJSONObject:@{@"id": @"stopped", @"status": @"prepared", @"root": engine.root, @"playlist": playlistURL.path, @"documents": @[]} options:0 error:NULL] writeToFile:journalFile atomically:YES], @"stopped journal");
        engine.presenterRunning = ^BOOL { return YES; };
        Check([engine interruptedApplyWaitsForPresenter], @"stopped apply waits for PP6");
        engine.presenterRunning = ^BOOL { return NO; };
        Check(![engine interruptedApplyWaitsForPresenter] && [engine finishInterruptedApply] == nil && ![NSFileManager.defaultManager fileExistsAtPath:journalFile], @"stopped apply without stage is cleared");

        // 1. 처음 연결: 모두 같음. 원본 없는 참조는 막지 않는다.
        NSArray *rows = [engine compare];
        Check(rows.count == 2, @"two nodes");
        NSDictionary *n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"same"] && [n1[@"missingServer"] integerValue] == 1 && [n1[@"missingLocal"] count] == 0, @"initial same with one missing original");
        Check([[engine.receipt document:@"1부기도.pro6"][@"version"] isEqual:@1], @"receipt records same documents");

        // 2. 웹에서 기도 내용 수정 + 순서 바꿈(찬양을 기도 앞으로).
        NSDictionary *prayerV2 = [web upload:Doc(@"기도 웹 수정") path:@"1부기도.pro6" previous:server[@"1부기도"]];
        NSDictionary *plan = [web request:[NSString stringWithFormat:@"/api/playlists/%@/plan?node=N1", libraryID] method:@"GET" body:nil headers:nil];
        NSArray *items = plan[@"items"];
        NSData *patch = [NSJSONSerialization dataWithJSONObject:@{@"items": @[@{@"id": items[0][@"id"]}, @{@"id": items[2][@"id"]}, @{@"id": items[1][@"id"]}, @{@"id": items[3][@"id"]}], @"baseNodeHash": plan[@"playlist"][@"sha256"]} options:0 error:NULL];
        [web request:[NSString stringWithFormat:@"/api/playlists/%@?node=N1", libraryID] method:@"PATCH" body:patch headers:@{@"Content-Type": @"application/json", @"If-Match": [NSString stringWithFormat:@"\"%@\"", registered[@"library"][@"version"]]}];

        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"orderChanged"] boolValue] && ![n1[@"macOrderChanged"] boolValue], @"server order change detected");
        Check([n1[@"documents"] count] == 1 && [n1[@"documents"][0][@"path"] isEqual:@"1부기도.pro6"] && [n1[@"macChangedDocuments"] count] == 0, @"only the edited document is received");
        Check([n1[@"missingServer"] integerValue] == 1, @"missing original still not a blocker");
        Check([RowNamed(rows, @"수요예배")[@"status"] isEqual:@"same"], @"other node untouched");

        // 3. 적용: 문서 바이트가 서버 v2가 되고, 순서는 바뀌고, 다른 노드 바이트는 그대로다.
        NSDictionary *result = [engine apply:@[n1]];
        Check([result[@"applied"] count] == 1 && [result[@"failed"] count] == 0, @"applied one node");
        Check([[NSData dataWithContentsOfFile:[docs stringByAppendingPathComponent:@"1부기도.pro6".decomposedStringWithCanonicalMapping]] isEqual:Doc(@"기도 웹 수정")], @"document bytes replaced");
        NSData *after = YBReadPlaylist(playlistURL);
        NSArray *order = [[YBPlaylistNode(after, @"N1")[@"items"] valueForKeyPath:@"attrs.displayName"] copy];
        Check([order isEqual:@[@"첫화면", @"오 신실하신 주", @"1부기도", @"새 찬양"]], @"node order replaced");
        Check([YBPlaylistNode(after, @"N2")[@"raw"] isEqual:YBPlaylistNode(local, @"N2")[@"raw"]], @"other node bytes identical");
        NSString *cuePath = YBPlaylistNode(after, @"N1")[@"items"][3][@"attrs"][@"filePath"];
        Check([cuePath isEqual:[docs stringByAppendingPathComponent:@"새 찬양.pro6"]], @"missing-original cue still points at the Mac file");
        NSString *backup = result[@"backup"];
        Check([[NSData dataWithContentsOfFile:[backup stringByAppendingPathComponent:@"documents/1부기도.pro6"]] isEqual:Doc(@"기도 원본")], @"previous document kept in backup");
        Check(![NSFileManager.defaultManager fileExistsAtPath:[profile stringByAppendingPathComponent:@"apply-journal.json"]], @"journal cleared");
        Check([[engine.receipt document:@"1부기도.pro6"][@"version"] isEqual:prayerV2[@"version"]], @"receipt updated to server version");

        // 4. 다시 비교: 모두 같음. 적용한 노드의 경로 표기(절대경로)가 서버 표기와 달라도 변경으로 보지 않는다.
        rows = [engine compare];
        Check([RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"], @"same after apply");

        // 4-1. 멈춘 적용을 마무리할 수 없음(그 사이 PP6가 재생목록을 다시 씀): PP6가 켜져 있으면 기다리고, 꺼져 있으면 치우고 다시 비교한다.
        NSString *stuckStage = [profile stringByAppendingPathComponent:@"stage/stuck"];
        Check([NSFileManager.defaultManager createDirectoryAtPath:stuckStage withIntermediateDirectories:YES attributes:nil error:NULL], @"stuck stage");
        NSData *stuckAfter = Playlist(docs, @[@[@"C-1", @"첫화면"]]), *playlistBeforeStuck = YBReadPlaylist(playlistURL);
        Check([Doc(@"기도 웹 수정") writeToFile:[stuckStage stringByAppendingPathComponent:@"0.pro6"] atomically:YES] && [stuckAfter writeToFile:[stuckStage stringByAppendingPathComponent:@"after.pro6pl"] atomically:YES], @"stuck stage files");
        NSDictionary *stuck = @{@"id": @"stuck", @"status": @"prepared", @"root": engine.root, @"playlist": playlistURL.path, @"moves": @[], @"trash": @[], @"images": @[],
                                @"documents": @[@{@"path": @"1부기도.pro6", @"staged": @"0.pro6", @"sha": YBHash(Doc(@"기도 웹 수정")), @"version": prayerV2[@"version"]}],
                                @"afterStaged": @"after.pro6pl", @"afterSha": YBHash(stuckAfter), @"beforeSha": [@"" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0], @"applied": @[@"1부 예배"]};
        Check([[NSJSONSerialization dataWithJSONObject:stuck options:0 error:NULL] writeToFile:journalFile atomically:YES], @"stuck journal");
        engine.presenterRunning = ^BOOL { return YES; }; BOOL stuckWaits = NO;
        @try { [engine finishInterruptedApply]; } @catch (NSException *e) { stuckWaits = YES; }
        Check(stuckWaits && [NSFileManager.defaultManager fileExistsAtPath:journalFile], @"a stuck apply waits while PP6 is running");
        engine.presenterRunning = ^BOOL { return NO; };
        NSString *cleared = [engine finishInterruptedApply];
        Check([cleared containsString:@"치우고 다시 비교"] && [cleared containsString:@"재생목록 파일이 바뀌었습니다"] && [engine.notice isEqual:cleared], @"a stuck apply is set aside with its reason");
        NSString *stuckBackup = [profile stringByAppendingPathComponent:@"backups/stuck"];
        Check(![NSFileManager.defaultManager fileExistsAtPath:journalFile] && ![NSFileManager.defaultManager fileExistsAtPath:stuckStage], @"stuck journal and stage leave the profile");
        Check([NSFileManager.defaultManager fileExistsAtPath:[stuckBackup stringByAppendingPathComponent:@"interrupted-journal.json"]] && [NSFileManager.defaultManager fileExistsAtPath:[stuckBackup stringByAppendingPathComponent:@"stage/after.pro6pl"]], @"stuck journal kept in its backup folder");
        Check([YBReadPlaylist(playlistURL) isEqual:playlistBeforeStuck], @"set-aside apply leaves the playlist alone");
        engine.notice = nil;
        rows = [engine compare];
        Check([RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"] && engine.notice == nil, @"compare runs normally after setting aside");
        // 폴더 설정이 바뀐 뒤의 멈춘 적용도 치운다. 다른 폴더의 영수증은 건드리지 않는다.
        Check([[NSJSONSerialization dataWithJSONObject:@{@"id": @"elsewhere", @"status": @"prepared", @"root": @"/Users/elsewhere/ProPresenter6", @"playlist": playlistURL.path, @"documents": @[]} options:0 error:NULL] writeToFile:journalFile atomically:YES], @"other-folder journal");
        rows = [engine compare];
        Check(![NSFileManager.defaultManager fileExistsAtPath:journalFile] && [engine.notice containsString:@"폴더가 지금 설정과 다릅니다"] && [RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"], @"other-folder journal is set aside and compare goes on");
        engine.notice = nil;

        // 5. Mac에서만 찬양 가사를 고침: 서버는 그대로이므로 건드리지 않는다(올리기는 2차).
        Check([Doc(@"찬양 1 Mac 수정") writeToFile:[docs stringByAppendingPathComponent:@"오 신실하신 주.pro6".decomposedStringWithCanonicalMapping] atomically:YES], @"mac edit");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"mac"] && [n1[@"macOnlyDocuments"] isEqual:@[@"오 신실하신 주.pro6"]] && [n1[@"documents"] count] == 0, @"mac-only edit left alone");

        // 6. 그 사이 웹에서도 같은 문서를 고침: 서버를 적용하고 Mac 것은 백업으로 남긴다.
        [web upload:Doc(@"찬양 1 웹 수정") path:@"오 신실하신 주.pro6" previous:server[@"오 신실하신 주"]];
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"macChangedDocuments"] isEqual:@[@"오 신실하신 주.pro6"]], @"both-sides change receives server and backs up Mac copy");
        result = [engine apply:@[n1]];
        Check([[NSData dataWithContentsOfFile:[docs stringByAppendingPathComponent:@"오 신실하신 주.pro6".decomposedStringWithCanonicalMapping]] isEqual:Doc(@"찬양 1 웹 수정")], @"server copy applied");
        Check([[NSData dataWithContentsOfFile:[result[@"backup"] stringByAppendingPathComponent:@"documents/오 신실하신 주.pro6"]] isEqual:Doc(@"찬양 1 Mac 수정")], @"Mac copy backed up");
        Check([result[@"revisions"] integerValue] == 1 && [result[@"revisionFailed"] count] == 0, @"Mac copy also kept as a server revision");

        // ── 2차: 올리기·되돌림·보관본·사용일·변경 일지·장치 열쇠 ──
        NSString *(^Local)(NSString *) = ^NSString *(NSString *name) { return [docs stringByAppendingPathComponent:[name stringByAppendingString:@".pro6"].decomposedStringWithCanonicalMapping]; };
        NSDictionary *(^Plan)(void) = ^NSDictionary *{ return [web request:[NSString stringWithFormat:@"/api/playlists/%@/plan?node=N1", libraryID] method:@"GET" body:nil headers:nil]; };
        NSDictionary *(^Meta)(NSString *) = ^NSDictionary *(NSString *path) { for (NSDictionary *d in Plan()[@"documents"]) if ([d[@"path"] isEqual:path]) return d; return nil; };
        NSArray *(^Revisions)(NSString *) = ^NSArray *(NSString *entity) { return [web request:[@"/api/sync/revisions?entity=" stringByAppendingString:Query(entity)] method:@"GET" body:nil headers:nil][@"revisions"]; };

        // 8. 사용 기록만 바뀜(PP6 송출): 내용 변경이 아니다. 사용일만 보고하고 서버 버전은 그대로.
        Check([DocUsed(@"첫화면", @"2026-10-05T09:00:00+09:00", 3) writeToFile:Local(@"첫화면") atomically:YES], @"usage edit");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"mac"] && [n1[@"usageOnly"] count] == 1 && [n1[@"macOnlyDocuments"] count] == 0 && [n1[@"documents"] count] == 0, @"usage-only change is not a content change");
        NSDictionary *up = [engine upload:rows];
        Check([up[@"usage"] integerValue] == 1 && [up[@"failed"] count] == 0, @"usage reported once for a document shared by two services");
        NSDictionary *first = [web head:server[@"첫화면"]];
        Check([first[@"version"] isEqual:@1] && [first[@"lastDateUsed"] isEqual:@"2026-10-05T00:00:00.000Z"], @"server usage updated without a version");
        rows = [engine compare];
        Check([RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"] && [RowNamed(rows, @"수요예배")[@"status"] isEqual:@"same"], @"same after usage report");

        // 9. Mac에서만 내용 수정: 서버 새 버전, 저장자는 Mac 이름.
        Check([Doc(@"기도 교회 수정") writeToFile:Local(@"1부기도") atomically:YES], @"mac content edit");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"mac"] && [n1[@"macOnlyDocuments"] isEqual:@[@"1부기도.pro6"]], @"mac-only content edit");
        up = [engine upload:rows];
        Check([up[@"uploaded"] isEqual:@[@"1부 예배"]] && [up[@"failed"] count] == 0, @"content uploaded");
        NSDictionary *prayerV3 = [web head:prayerV2];
        Check([prayerV3[@"version"] isEqual:@3] && [prayerV3[@"updatedBy"] isEqual:@"교회 Mac"] && [prayerV3[@"sha256"] isEqual:YBHash(Doc(@"기도 교회 수정"))], @"server holds the Mac version");
        Check([RowNamed([engine compare], @"1부 예배")[@"status"] isEqual:@"same"], @"same after content upload");

        // 10. Mac에서만 순서 변경: 그 예배 노드만 서버에서 교체한다.
        NSArray *macOrder = @[@[@"C-2", @"1부기도"], @[@"C-1", @"첫화면"], @[@"C-3", @"오 신실하신 주"], @[@"C-4", @"새 찬양"]];
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N1", NodeXML(docs, macOrder)) writeToFile:playlistURL.path atomically:YES], @"mac reorder");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"mac"] && [n1[@"macOnlyOrder"] boolValue] && ![n1[@"orderChanged"] boolValue], @"mac-only order change");
        NSData *n2Before = [YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2")[@"raw"] dataUsingEncoding:NSUTF8StringEncoding];
        up = [engine upload:rows];
        Check([up[@"uploaded"] isEqual:@[@"1부 예배"]], @"order uploaded");
        Check([[Plan()[@"items"] valueForKey:@"id"] isEqual:@[@"C-2", @"C-1", @"C-3", @"C-4"]], @"server node replaced");
        Check([[YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2")[@"raw"] dataUsingEncoding:NSUTF8StringEncoding] isEqual:n2Before], @"upload does not touch Mac files");
        Check([RowNamed([engine compare], @"1부 예배")[@"status"] isEqual:@"same"], @"same after order upload");

        // 11. 양쪽에서 순서 변경: 서버 순서를 적용하고 Mac 순서는 서버 보관본으로. 그 뒤 PP6가 옛 순서를 다시 쓰면 되돌림이다.
        NSDictionary *webPlan = Plan();
        NSData *reorder = [NSJSONSerialization dataWithJSONObject:@{@"items": @[@{@"id": @"C-1"}, @{@"id": @"C-2"}, @{@"id": @"C-3"}, @{@"id": @"C-4"}], @"baseNodeHash": webPlan[@"playlist"][@"sha256"]} options:0 error:NULL];
        [web request:[NSString stringWithFormat:@"/api/playlists/%@?node=N1", libraryID] method:@"PATCH" body:reorder headers:@{@"Content-Type": @"application/json", @"If-Match": [NSString stringWithFormat:@"\"%@\"", webPlan[@"library"][@"version"]]}];
        NSString *oldMacOrder = NodeXML(docs, @[@[@"C-3", @"오 신실하신 주"], @[@"C-1", @"첫화면"], @[@"C-2", @"1부기도"], @[@"C-4", @"새 찬양"]]);
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N1", oldMacOrder) writeToFile:playlistURL.path atomically:YES], @"mac reorder again");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"orderChanged"] boolValue] && [n1[@"macOrderChanged"] boolValue], @"both-sides order change receives the server order");
        result = [engine apply:@[n1]];
        NSString *nodeEntity = [libraryID stringByAppendingString:@":N1"];
        Check([result[@"revisions"] integerValue] == 1 && [result[@"revisionFailed"] count] == 0 && Revisions(nodeEntity).count == 1, @"Mac order kept as a server revision");
        Check([[[YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"items"] valueForKeyPath:@"attrs.UUID"] copy] isEqual:@[@"C-1", @"C-2", @"C-3", @"C-4"]], @"server order applied");
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N1", oldMacOrder) writeToFile:playlistURL.path atomically:YES], @"PP6 rewrites the replaced order");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"revertedOrder"] boolValue] && ![n1[@"macOrderChanged"] boolValue] && ![n1[@"macOnlyOrder"] boolValue], @"rewritten old order is detected as a revert, not a Mac edit");
        result = [engine apply:@[n1]];
        Check([result[@"revisions"] integerValue] == 0 && Revisions(nodeEntity).count == 1, @"a revert is not uploaded");
        Check([RowNamed([engine compare], @"1부 예배")[@"status"] isEqual:@"same"], @"same after re-applying");

        // 순서 강제 덮어쓰기: 권장 방향을 뒤집어도 문서·다른 예배는 그대로이며 되돌리기·변경 감지는 유지한다.
        NSData *orderBefore = YBReadPlaylist(playlistURL), *prayerBefore = [NSData dataWithContentsOfFile:Local(@"1부기도")];
        Check([YBPlaylistReplacing(orderBefore, @"N1", NodeXML(docs, macOrder)) writeToFile:playlistURL.path atomically:YES], @"force order local edit");
        NSDictionary *forceRow = RowNamed([engine compare], @"1부 예배");
        engine.presenterRunning = ^BOOL { return YES; };
        BOOL forceBlocked = NO; @try { [engine overwriteOrder:forceRow fromServer:YES]; } @catch (NSException *e) { forceBlocked = [e.reason containsString:@"ProPresenter"]; }
        Check(forceBlocked, @"force server order refuses running PP6");
        engine.presenterRunning = ^BOOL { return NO; };
        result = [engine overwriteOrder:forceRow fromServer:YES];
        Check([result[@"failed"] count] == 0 && [YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"raw"] isEqual:YBPlaylistNode(orderBefore, @"N1")[@"raw"]], @"force server order overrides Mac-only order");
        Check([[NSData dataWithContentsOfFile:Local(@"1부기도")] isEqual:prayerBefore] && [YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2")[@"raw"] isEqual:YBPlaylistNode(orderBefore, @"N2")[@"raw"]], @"force order preserves documents and other nodes");
        [engine undoLastApply];
        forceRow = RowNamed([engine compare], @"1부 예배");
        result = [engine overwriteOrder:forceRow fromServer:NO];
        Check([result[@"failed"] count] == 0 && [[Plan()[@"items"] valueForKey:@"id"] isEqual:@[@"C-2", @"C-1", @"C-3", @"C-4"]], @"force Mac order uploads restored order");
        forceBlocked = NO; @try { [engine overwriteOrder:forceRow fromServer:NO]; } @catch (NSException *e) { forceBlocked = [e.reason containsString:@"서버 순서가 바뀌었습니다"]; }
        Check(forceBlocked, @"force order rejects stale server choice");
        forceRow = RowNamed([engine compare], @"1부 예배");
        Check([orderBefore writeToFile:playlistURL.path atomically:YES], @"restore local test order");
        forceBlocked = NO; @try { [engine overwriteOrder:forceRow fromServer:NO]; } @catch (NSException *e) { forceBlocked = [e.reason containsString:@"Mac 재생목록이 바뀌었습니다"]; }
        Check(forceBlocked, @"force order rejects stale Mac choice");
        [engine overwriteOrder:RowNamed([engine compare], @"1부 예배") fromServer:NO];

        // 명시적으로 Mac에서 지운 문서는 재비교·적용 뒤에도 되살리지 않고, 명시적 받기로만 복구한다.
        [engine compare];
        engine.trashItem = ^NSString *(NSString *absolute) {
            NSString *target = [area stringByAppendingPathComponent:@"deleted-prayer.pro6"];
            return [NSFileManager.defaultManager moveItemAtPath:absolute toPath:target error:NULL] ? target : nil;
        };
        [engine trashOnMac:@"1부기도.pro6"];
        NSDictionary *deletedRow = RowNamed([engine compare], @"1부 예배");
        Check([deletedRow[@"explicitlyDeletedDocuments"] containsObject:@"1부기도.pro6"] && ![[deletedRow[@"documents"] valueForKey:@"path"] containsObject:@"1부기도.pro6"], @"explicit Mac deletion excluded from receiving");
        [engine apply:@[deletedRow]];
        Check(![NSFileManager.defaultManager fileExistsAtPath:Local(@"1부기도")], @"apply does not restore explicitly deleted document");
        [engine.receipt setLedger:@"1부기도.pro6" id:server[@"1부기도"][@"id"] version:Meta(@"1부기도.pro6")[@"version"] sha:Meta(@"1부기도.pro6")[@"sha256"] state:@"active"];
        [engine takeServer:@"1부기도.pro6"];
        Check([NSFileManager.defaultManager fileExistsAtPath:Local(@"1부기도")] && [RowNamed([engine compare], @"1부 예배")[@"explicitlyDeletedDocuments"] count] == 0, @"explicit restore clears Mac deletion marker");

        // 12. 같은 문서를 웹과 Mac에서 고침: 서버 것을 적용하고 Mac 것은 서버 보관본(+ Mac 백업).
        NSDictionary *song = Meta(@"오 신실하신 주.pro6");
        Check([Doc(@"찬양 1 교회 수정") writeToFile:Local(@"오 신실하신 주") atomically:YES], @"mac edit song");
        [web upload:Doc(@"찬양 1 웹 다시") path:@"오 신실하신 주.pro6" previous:song];
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"macChangedDocuments"] isEqual:@[@"오 신실하신 주.pro6"]] && [n1[@"macChangedReasons"][@"오 신실하신 주.pro6"] isEqual:@"both-changed"], @"both-sides document change");
        result = [engine apply:@[n1]];
        NSArray *songRevisions = Revisions(song[@"id"]);
        // 6번의 양쪽 수정도 보관본을 남겼으므로 이 문서의 보관본은 둘이다.
        NSArray *macCopies = [songRevisions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"sha256 == %@ AND reason == 'both-changed'", YBHash(Doc(@"찬양 1 교회 수정"))]];
        Check([result[@"revisions"] integerValue] == 1 && songRevisions.count == 2 && macCopies.count == 1, @"Mac copy kept on the server");
        Check([[NSData dataWithContentsOfFile:Local(@"오 신실하신 주")] isEqual:Doc(@"찬양 1 웹 다시")], @"server copy applied");

        // 12-1. 양쪽 수정을 사람이 고름: Mac 것 올리기. 서버에 Mac 바이트가 새 버전으로 올라가고 Mac 파일은 그대로다. 받을 것이 없어진 줄은 뺀다.
        Check([Doc(@"찬양 1 교회 고름") writeToFile:Local(@"오 신실하신 주") atomically:YES], @"mac edit song again");
        [web upload:Doc(@"찬양 1 웹 고름") path:@"오 신실하신 주.pro6" previous:Meta(@"오 신실하신 주.pro6")];
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"macChangedReasons"][@"오 신실하신 주.pro6"] isEqual:@"both-changed"], @"both-sides change to choose");
        result = [engine syncRows:@[n1] forced:nil automatic:NO choices:@{@"오 신실하신 주.pro6": @"mac"}];
        Check([result[@"chosen"][@"mac"] isEqual:@[@"오 신실하신 주.pro6"]] && [result[@"chosen"][@"emptied"] isEqual:@[@"1부 예배"]] && result[@"apply"] == nil, @"Mac choice uploads and receives nothing");
        Check([[NSData dataWithContentsOfFile:Local(@"오 신실하신 주")] isEqual:Doc(@"찬양 1 교회 고름")] && [Meta(@"오 신실하신 주.pro6")[@"sha256"] isEqual:YBHash(Doc(@"찬양 1 교회 고름"))], @"server holds the chosen Mac copy");
        Check([RowNamed([engine compare], @"1부 예배")[@"status"] isEqual:@"same"], @"same after choosing the Mac copy");
        // 12-2. 이번에 건너뛰기: 받지도 올리지도 않는다. 다음 비교에서 다시 묻는다.
        Check([Doc(@"찬양 1 교회 건너뜀") writeToFile:Local(@"오 신실하신 주") atomically:YES], @"mac edit song to skip");
        NSDictionary *skippedServer = [web upload:Doc(@"찬양 1 웹 건너뜀") path:@"오 신실하신 주.pro6" previous:Meta(@"오 신실하신 주.pro6")];
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        result = [engine syncRows:@[n1] forced:nil automatic:NO choices:@{@"오 신실하신 주.pro6": @"skip"}];
        Check([result[@"chosen"][@"skipped"] isEqual:@[@"오 신실하신 주.pro6"]] && [[NSData dataWithContentsOfFile:Local(@"오 신실하신 주")] isEqual:Doc(@"찬양 1 교회 건너뜀")] && [Meta(@"오 신실하신 주.pro6")[@"version"] isEqual:skippedServer[@"version"]], @"skip leaves both sides alone");
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"macChangedReasons"][@"오 신실하신 주.pro6"] isEqual:@"both-changed"], @"skipped document is asked again next time");
        // 12-3. 서버 것 받기는 고르지 않은 것과 같다. 다음 검사를 위해 같음으로 되돌린다.
        result = [engine syncRows:@[n1] forced:nil automatic:NO choices:@{@"오 신실하신 주.pro6": @"server"}];
        Check([[NSData dataWithContentsOfFile:Local(@"오 신실하신 주")] isEqual:Doc(@"찬양 1 웹 건너뜀")] && [result[@"apply"][@"revisions"] integerValue] == 1, @"server choice receives and keeps the Mac copy");
        Check([RowNamed([engine compare], @"1부 예배")[@"status"] isEqual:@"same"], @"same after the choice tests");

        // 13. 받아 덮을 때 Mac의 사용일·사용 횟수는 유지한다. 사용일만 다른 Mac 파일은 백업·보관본 대상이 아니다.
        [web upload:Doc(@"첫화면 웹") path:@"첫화면.pro6" previous:first];
        rows = [engine compare]; n1 = RowNamed(rows, @"1부 예배"); NSDictionary *n2 = RowNamed(rows, @"수요예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"documents"] count] == 1 && [n1[@"macChangedDocuments"] count] == 0, @"Mac copy that only differs in usage is received without a revision");
        result = [engine apply:@[n1, n2]];
        Check([result[@"revisions"] integerValue] == 0 && [[NSData dataWithContentsOfFile:Local(@"첫화면")] isEqual:DocUsed(@"첫화면 웹", @"2026-10-05T09:00:00+09:00", 3)], @"server content with the Mac usage kept");
        rows = [engine compare];
        Check([RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"] && [RowNamed(rows, @"수요예배")[@"status"] isEqual:@"same"], @"same after usage-keeping apply");

        // 14. 변경 일지: 처음엔 번호만, 바뀐 것이 없으면 비교하지 않음, 이 예배의 문서가 바뀌면 비교, 무관한 문서는 무시.
        NSDictionary *check = [engine checkChanges];
        Check([check[@"relevant"] boolValue] && [check[@"head"] integerValue] > 0, @"first check takes the head only");
        [engine markSeen:check[@"head"]];
        Check(![[engine checkChanges][@"relevant"] boolValue], @"nothing new since head");
        [web upload:Doc(@"무관한 광고") path:@"광고 보관.pro6" previous:nil];
        check = [engine checkChanges];
        Check(![check[@"relevant"] boolValue], @"a document outside the services is ignored");
        [engine markSeen:check[@"head"]];
        NSDictionary *prayerV4 = [web upload:Doc(@"기도 웹 넷째") path:@"1부기도.pro6" previous:prayerV3];
        check = [engine checkChanges];
        Check([check[@"relevant"] boolValue], @"a used document change triggers a compare");

        // 15. 장치 열쇠: 비밀번호 세션으로 발급, 열쇠만으로 비교·적용 보고.
        NSString *token = [mac registerDevice:@"교회 Mac"];
        Check([token hasPrefix:@"ybd_"] && [mac.deviceID length] == 32, @"device key issued");
        YB2Server *keyOnly = [[YB2Server alloc] initWithOrigin:origin allowLocalTestServer:YES]; keyOnly.deviceToken = token;
        Check(keyOnly.cookie == nil, @"key-only server has no cookie");
        [engine.receipt close];
        YB2Engine *resident = [[YB2Engine alloc] initWithServer:keyOnly root:docs playlist:playlistURL profile:profile];
        resident.presenterRunning = ^BOOL { return NO; };
        rows = [resident compare]; n1 = RowNamed(rows, @"1부 예배");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"documents"][0][@"version"] isEqual:prayerV4[@"version"]], @"device key compares");
        [resident reportApplied:check[@"head"] rows:rows];
        NSDictionary *device = [web request:@"/api/sync/devices" method:@"GET" body:nil headers:nil][@"devices"][0];
        Check([device[@"appliedSeq"] isEqual:check[@"head"]] && [device[@"pending"] count] == 1 && [device[@"pending"][0][@"entity"] isEqual:nodeEntity], @"applied report with the waiting service");
        result = [resident apply:@[n1]];
        Check([result[@"applied"] count] == 1, @"device key applies");
        // [적용]이 받은 것을 다음 적용 보고가 서버에 알린다(Sync 기록 '받기'). 한 번 보내면 비운다.
        NSDictionary *afterApply = [resident checkChanges];
        [resident reportApplied:afterApply[@"head"] rows:[resident compare]];
        NSArray *events = [web request:@"/api/status" method:@"GET" body:nil headers:nil][@"syncEvents"];
        NSDictionary *receivedEvent = nil; for (NSDictionary *e in events) if ([e[@"kind"] isEqual:@"received"]) receivedEvent = e;
        Check([receivedEvent[@"names"] isEqual:@[@"1부 예배"]] && [receivedEvent[@"counts"][@"documents"] isEqual:@1] && [receivedEvent[@"all"] containsObject:@"1부기도"], [NSString stringWithFormat:@"received report after apply: %@", receivedEvent]);
        [resident reportApplied:afterApply[@"head"] rows:[resident compare]];
        NSUInteger receivedCount = 0; for (NSDictionary *e in [web request:@"/api/status" method:@"GET" body:nil headers:nil][@"syncEvents"]) if ([e[@"kind"] isEqual:@"received"]) receivedCount++;
        Check(receivedCount == 1, @"a later report without a new apply adds no received line");
        // 백업 정리: 가장 최근 적용 회차만 남기고 나머지는 macOS 휴지통(검사에서는 시험 폴더)으로.
        NSString *backups = [profile stringByAppendingPathComponent:@"backups"], *backupTrash = [area stringByAppendingPathComponent:@"trash-bin"];
        [NSFileManager.defaultManager createDirectoryAtPath:backupTrash withIntermediateDirectories:YES attributes:nil error:NULL];
        for (NSString *old in @[@"20200101-000000-old1", @"20200102-000000-old2"]) {
            NSString *folder = [backups stringByAppendingPathComponent:old];
            [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
            Check([[NSMutableData dataWithLength:3000] writeToFile:[folder stringByAppendingPathComponent:@"a.pro6"] atomically:YES], @"old backup");
        }
        NSString *lastApplyID = [resident.receipt value:@"lastApplyID"];
        NSDictionary *summary = [resident backupSummary];
        Check(lastApplyID.length && [summary[@"keep"] isEqual:lastApplyID] && [summary[@"count"] unsignedIntegerValue] >= 3 && [summary[@"bytes"] unsignedLongLongValue] >= 6000, [NSString stringWithFormat:@"backup summary: %@", summary]);
        resident.trashItem = ^NSString *(NSString *absolute) {
            NSString *target = [backupTrash stringByAppendingPathComponent:absolute.lastPathComponent];
            return [NSFileManager.defaultManager moveItemAtPath:absolute toPath:target error:NULL] ? target : nil;
        };
        NSDictionary *cleaned = [resident trashBackupsKeepingLastApply];
        NSArray *left = [NSFileManager.defaultManager contentsOfDirectoryAtPath:backups error:NULL];
        Check([left isEqual:@[lastApplyID]] && [cleaned[@"moved"] unsignedIntegerValue] == [summary[@"count"] unsignedIntegerValue] - 1 && [cleaned[@"bytes"] unsignedLongLongValue] >= 6000 && [cleaned[@"failed"] count] == 0, [NSString stringWithFormat:@"only the last apply backup stays: %@ %@", left, cleaned]);
        Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:backupTrash error:NULL] containsObject:@"20200101-000000-old1"] && [[resident backupSummary][@"count"] isEqual:@1], @"old backups moved to the trash");
        Check([resident lastApply] != nil, @"the last apply can still be undone");
        // 점검 목록 글: Mac 쪽 사실과 함께 보내면 서버가 서버 상태를 붙인 글을 돌려준다.
        NSString *reviewText = [resident reviewReport:@[@{@"list": @"같은 이름, 다른 내용", @"title": @"1부기도.pro6", @"path": @"1부기도.pro6", @"detail": @"시험", @"actions": @[@"server"]}] rows:@[] status:@{@"build": @1}];
        // 그림 보기: 서버 원본 바이트를 받는다(파일로 쓰지 않음).
        const unsigned char previewPNG[] = {137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4}; NSData *previewBytes = [NSData dataWithBytes:previewPNG length:sizeof previewPNG];
        [mac uploadMedia:previewBytes sha256:YBHash(previewBytes)];
        Check([[resident serverImage:YBHash(previewBytes)] isEqual:previewBytes], @"server image preview bytes");
        BOOL missingImage = NO; @try { [resident serverImage:[@"" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0]]; } @catch (NSException *e) { missingImage = YES; }
        Check(missingImage, @"preview of an image the server does not have fails with a message");
        Check([reviewText hasPrefix:@"# 예배온 Sync 점검 목록"] && [reviewText rangeOfString:@"Mac: Mac 파일 있음"].location != NSNotFound && [reviewText rangeOfString:@"서버: 문서 v"].location != NSNotFound, reviewText);
        engine = resident;

        // 15'. 현황·원격 지원(장치 열쇠만). 명령 보내기는 관리자 몫이라 Worker 검사(remote-support.test.mjs)가 맡는다.
        [keyOnly postStatus:@{@"summary": @"받을 예배 1개", @"presenter": @NO, @"rows": @[@{@"node": n1[@"key"] ?: @"", @"name": @"1부 예배", @"status": @"receive"}]}];
        device = [web request:@"/api/sync/devices" method:@"GET" body:nil headers:nil][@"devices"][0];
        Check([device[@"status"][@"summary"] isEqual:@"받을 예배 1개"] && [device[@"statusAt"] length] > 0, @"status report visible on the web");
        NSDictionary *idle = [keyOnly takeCommands];
        Check([idle[@"commands"] count] == 0 && [idle[@"supportUntil"] isKindOfClass:NSNull.class], @"no commands outside the support window");
        NSString *until = [keyOnly openSupport:30];
        Check(until.length > 0 && [[keyOnly takeCommands][@"supportUntil"] isEqual:until], @"support window opens for the device");
        BOOL closedCommand = NO; @try { [keyOnly finishCommand:NSUUID.UUID.UUIDString.lowercaseString state:@"done" message:@""]; } @catch (NSException *e) { closedCommand = [e.reason hasPrefix:@"HTTP 409"]; }
        Check(closedCommand, @"result for a command never taken is refused");
        [keyOnly closeSupport];
        Check([[keyOnly takeCommands][@"supportUntil"] isKindOfClass:NSNull.class], @"support window closes");

        // ── 3차: 장부 사본·새 문서·서버 휴지통·이름 바꾸기·Mac 새 예배 ──
        NSDictionary *(^Post)(NSString *, id, NSDictionary *) = ^NSDictionary *(NSString *route, id body, NSDictionary *extra) {
            NSMutableDictionary *headers = [@{@"Content-Type": @"application/json"} mutableCopy]; [headers addEntriesFromDictionary:extra ?: @{}];
            return [web request:route method:@"POST" body:[NSJSONSerialization dataWithJSONObject:body options:0 error:NULL] headers:headers];
        };
        // 관리자 확인(사람 세션 + 관리자 비밀번호) 쿠키를 붙인 머리글
        NSDictionary *(^Admin)(void) = ^NSDictionary *{
            NSMutableURLRequest *login = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:@"/api/admin"]]];
            login.HTTPMethod = @"POST"; login.HTTPShouldHandleCookies = NO; login.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"password": @"native-integration-only-admin"} options:0 error:NULL];
            [login setValue:web.cookie forHTTPHeaderField:@"Cookie"]; [login setValue:origin forHTTPHeaderField:@"Origin"]; [login setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            __block NSString *adminCookie = nil; dispatch_semaphore_t loggedIn = dispatch_semaphore_create(0);
            [[NSURLSession.sharedSession dataTaskWithRequest:login completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSDictionary *fields = [(NSHTTPURLResponse *)response allHeaderFields];
                for (NSString *key in fields) if ([key caseInsensitiveCompare:@"Set-Cookie"] == NSOrderedSame) adminCookie = [fields[key] componentsSeparatedByString:@";"].firstObject;
                dispatch_semaphore_signal(loggedIn);
            }] resume];
            dispatch_semaphore_wait(loggedIn, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            Check([adminCookie hasPrefix:@"__Host-yebaeon-admin="], @"admin cookie");
            return @{@"Cookie": [NSString stringWithFormat:@"%@; %@", web.cookie, adminCookie]};
        };
        NSDictionary *(^LibraryTag)(void) = ^NSDictionary *{ return @{@"If-Match": [NSString stringWithFormat:@"\"%@\"", Plan()[@"library"][@"version"]]}; };
        NSArray *(^Sync)(void) = ^NSArray *{ NSDictionary *c = [engine checkChanges]; NSArray *r = [engine compare]; [engine markSeen:c[@"head"]]; return r; };
        NSString *trashBin = [area stringByAppendingPathComponent:@"Trash"];
        [NSFileManager.defaultManager createDirectoryAtPath:trashBin withIntermediateDirectories:YES attributes:nil error:NULL];
        engine.trashItem = ^NSString *(NSString *absolute) {
            NSString *target = [trashBin stringByAppendingPathComponent:absolute.lastPathComponent];
            return [NSFileManager.defaultManager moveItemAtPath:absolute toPath:target error:NULL] ? target : nil;
        };

        // 16. 장부 사본을 만들고, 서버에 없던 Mac 문서(새 문서·처음부터 원본이 없던 '새 찬양')를 올린다. 그 문서의 허용 폴더 이미지도 올린다.
        rows = Sync();
        Check([engine.receipt ledger:@"1부기도.pro6"] != nil && [[engine.receipt ledger:@"광고 보관.pro6"][@"state"] isEqual:@"active"], @"ledger copy built from the R2 ledger");
        NSString *mediaDir = @"/Users/Shared/Renewed Vision Media/YebaeOn", *imageName = [NSString stringWithFormat:@"sync2-test-%@.png", NSUUID.UUID.UUIDString];
        NSString *imagePath = [mediaDir stringByAppendingPathComponent:imageName];
        unsigned char png[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0};
        BOOL withImage = [NSFileManager.defaultManager createDirectoryAtPath:mediaDir withIntermediateDirectories:YES attributes:nil error:NULL] && [[NSData dataWithBytes:png length:sizeof png] writeToFile:imagePath atomically:YES];
        NSString *imageXML = withImage ? [NSString stringWithFormat:@"이미지 <RVImageElement source=\"file:///Users/Shared/Renewed%%20Vision%%20Media/YebaeOn/%@\"/>", imageName] : @"이미지 없음";
        Check([Doc(imageXML) writeToFile:Local(@"새 문서") atomically:YES], @"new mac document");
        NSDictionary *created = [engine uploadNew];
        Check([[NSSet setWithArray:created[@"created"]] isEqual:[NSSet setWithArray:@[@"새 문서.pro6", @"새 찬양.pro6"]]] && [created[@"failed"] count] == 0, @"new Mac documents uploaded once");
        Check([[engine uploadNew][@"created"] count] == 0, @"no second upload");
        if (withImage) {
            Check([created[@"media"] integerValue] == 1, @"image referenced by the new document uploaded");
            NSArray *paths = [web request:@"/api/media/paths" method:@"GET" body:nil headers:nil][@"paths"];
            Check([[paths valueForKey:@"path"] containsObject:imagePath], @"image path registered");
            [NSFileManager.defaultManager removeItemAtPath:imagePath error:NULL];
        }
        NSDictionary *(^ServerDoc)(NSString *) = ^NSDictionary *(NSString *path) {
            NSDictionary *found = [web request:[@"/api/documents?checkPath=" stringByAppendingString:Query(path)] method:@"GET" body:nil headers:nil];
            Check(![found[@"available"] boolValue], [@"server has " stringByAppendingString:path]);
            for (NSDictionary *d in [web request:[@"/api/documents?q=" stringByAppendingString:Query([path stringByDeletingPathExtension])] method:@"GET" body:nil headers:nil][@"documents"]) if ([d[@"path"] isEqual:path]) return d;
            return nil;
        };
        NSDictionary *newDoc = ServerDoc(@"새 문서.pro6");
        Check(newDoc && [newDoc[@"updatedBy"] isEqual:@"교회 Mac"], @"new document stored by the Mac");

        // 17. 웹에서 문서 이름 바꾸기 → Mac은 [적용] 때 파일 이름을 바꾸고 모든 예배의 참조를 고친다.
        NSDictionary *prayer = Meta(@"1부기도.pro6");
        Post([NSString stringWithFormat:@"/api/documents/%@/rename", prayer[@"id"]], @{@"path": @"1부 기도문.pro6"}, @{@"If-Match": [NSString stringWithFormat:@"\"%@\"", prayer[@"version"]]});
        rows = Sync(); NSDictionary *actions = RowNamed(rows, @"문서 정리(서버)");
        Check([actions[@"status"] isEqual:@"actions"] && [actions[@"renames"] count] == 1 && [actions[@"renames"][0][@"to"] isEqual:@"1부 기도문.pro6"], @"server rename waits for apply");
        Check([NSFileManager.defaultManager fileExistsAtPath:Local(@"1부기도")], @"compare does not rename");
        result = [engine apply:@[actions]];
        Check([result[@"failed"] count] == 0 && ![NSFileManager.defaultManager fileExistsAtPath:Local(@"1부기도")] && [NSFileManager.defaultManager fileExistsAtPath:Local(@"1부 기도문")], @"file renamed on apply");
        NSString *renamedCue = nil;
        for (NSDictionary *cue in YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"items"]) if ([cue[@"attrs"][@"filePath"] hasSuffix:@"기도문.pro6"]) renamedCue = cue[@"attrs"][@"displayName"];
        Check([renamedCue isEqual:@"1부 기도문"], @"playlist reference and cue name follow the rename");
        rows = Sync();
        Check(RowNamed(rows, @"문서 정리(서버)") == nil && [RowNamed(rows, @"1부 예배")[@"status"] isEqual:@"same"], @"same after rename");
        Check([engine.receipt document:@"1부 기도문.pro6"] != nil && [engine.receipt document:@"1부기도.pro6"] == nil, @"receipt follows the rename");

        // 17-1. Mac에서 이름만 바꾼 문서: 바이트가 같은 "옛 경로 사라짐 + 새 경로 생김"은 새 문서가 아니라 서버 이름 바꾸기로 올린다(id 유지).
        Check([Doc(@"이름 시험") writeToFile:Local(@"이름 시험") atomically:YES], @"document to rename on the mac");
        Check([[engine uploadNew][@"created"] isEqual:@[@"이름 시험.pro6"]], @"document before the mac rename uploaded");
        NSString *renameID = [engine.receipt ledger:@"이름 시험.pro6"][@"id"];
        Check([NSFileManager.defaultManager moveItemAtPath:Local(@"이름 시험") toPath:Local(@"이름 바꾼 시험") error:NULL], @"mac renames the file");
        NSDictionary *macRename = [engine uploadNew];
        Check([macRename[@"created"] count] == 0 && [macRename[@"renamed"] count] == 1 && [macRename[@"renamed"][0][@"to"] isEqual:@"이름 바꾼 시험.pro6"] && [macRename[@"failed"] count] == 0, @"mac rename sent as a rename, not a new document");
        Check([[web request:[@"/api/documents/" stringByAppendingString:renameID] method:@"GET" body:nil headers:nil][@"document"][@"path"] isEqual:@"이름 바꾼 시험.pro6"], @"server keeps the id under the new name");
        Check([[web request:[@"/api/documents?checkPath=" stringByAppendingString:Query(@"이름 시험.pro6")] method:@"GET" body:nil headers:nil][@"available"] boolValue], @"old name freed on the server");
        Check([engine.receipt document:@"이름 바꾼 시험.pro6"] != nil && [engine.receipt document:@"이름 시험.pro6"] == nil && [[engine.receipt ledger:@"이름 바꾼 시험.pro6"][@"id"] isEqual:renameID], @"receipt and ledger follow the mac rename");
        rows = Sync();
        Check(RowNamed(rows, @"문서 정리(서버)") == nil && [[engine uploadNew][@"created"] count] == 0, @"own rename leaves nothing to apply or upload");

        // 18. 웹에서 휴지통: 예배가 아직 쓰는 문서는 두고, 안 쓰는 문서는 [적용] 때 macOS 휴지통으로.
        NSDictionary *opening = Meta(@"첫화면.pro6");
        Post([NSString stringWithFormat:@"/api/documents/%@/state", opening[@"id"]], @{@"action": @"trash"}, nil);
        Post([NSString stringWithFormat:@"/api/documents/%@/state", newDoc[@"id"]], @{@"action": @"trash"}, nil);
        rows = Sync(); actions = RowNamed(rows, @"서버 휴지통 정리");
        Check([actions[@"bulk"] boolValue] && [actions[@"trashes"] count] == 1 && [actions[@"trashes"][0][@"path"] isEqual:@"새 문서.pro6"] && [RowNamed(rows, @"문서 정리(서버)")[@"actionHolds"] count] == 1, @"trash moves get their own bulk row, a document still used by a service is held");
        result = [engine apply:@[actions]];
        Check(![NSFileManager.defaultManager fileExistsAtPath:Local(@"새 문서")] && [NSFileManager.defaultManager fileExistsAtPath:[trashBin stringByAppendingPathComponent:[@"새 문서.pro6" decomposedStringWithCanonicalMapping]]] , @"unused document moved to the trash");
        Post([NSString stringWithFormat:@"/api/documents/%@/state", opening[@"id"]], @{@"action": @"untrash"}, nil);
        rows = Sync();
        Check(RowNamed(rows, @"문서 정리(서버)") == nil && RowNamed(rows, @"서버 휴지통 정리") == nil, @"untrash cancels the waiting move");
        Check([[engine uploadNew][@"created"] count] == 0, @"a trashed server document is not uploaded again");
        // 18-0. 서버 휴지통 문서를 Mac에서 고쳤으면 보류. 사람이 [서버에서 꺼내기] 또는 [Mac에서도 지우기]로 정한다.
        for (NSString *name in @[@"보류 꺼내기", @"보류 지우기"]) {
            NSData *bytes = Doc(name);
            NSDictionary *made = [web upload:bytes path:[name stringByAppendingString:@".pro6"] previous:nil];
            Check([bytes writeToFile:Local(name) atomically:YES], @"local copy");
            Sync();
            Post([NSString stringWithFormat:@"/api/documents/%@/state", made[@"id"]], @{@"action": @"trash"}, nil);
            Check([Doc([name stringByAppendingString:@" Mac 수정"]) writeToFile:Local(name) atomically:YES], @"mac edit");
            NSDictionary *held = RowNamed(Sync(), @"문서 정리(서버)");
            Check([[held[@"actionHolds"] valueForKey:@"reason"] containsObject:@"서버 휴지통에 있음 · Mac에서 고침"], [NSString stringWithFormat:@"edited trashed document held: %@", held]);
            NSString *path = [name stringByAppendingString:@".pro6"];
            if ([name hasSuffix:@"꺼내기"]) {
                [engine untrashOnServer:path];
                Check([[web request:[@"/api/documents/" stringByAppendingString:made[@"id"]] method:@"GET" body:nil headers:nil][@"document"][@"state"] isEqual:@"active"], @"untrashed on the server");
                Check([NSFileManager.defaultManager fileExistsAtPath:Local(name)], @"mac edit kept");
                Check([bytes writeToFile:Local(name) atomically:YES], @"test cleanup: mac file back to the server content");
            } else {
                [engine acceptServerTrash:path];
                Check(![NSFileManager.defaultManager fileExistsAtPath:Local(name)], @"mac file moved to the trash too");
            }
            Check(![[RowNamed(Sync(), @"문서 정리(서버)")[@"actionHolds"] valueForKey:@"path"] containsObject:path], [@"hold resolved: " stringByAppendingString:name]);
        }

        // 18-1. 고아 그림: 관리자가 서버에서 휴지통에 넣으면(그 뒤 비워도) [적용] 때 서버가 알던 그대로인 파일만 macOS 휴지통으로 옮긴다. Mac 문서가 아직 쓰는 그림은 둔다.
        NSString *orphanPath = [mediaDir stringByAppendingPathComponent:[NSString stringWithFormat:@"sync2-orphan-%@.png", NSUUID.UUID.UUIDString]];
        NSString *usedPath = [mediaDir stringByAppendingPathComponent:[NSString stringWithFormat:@"sync2-orphan-used-%@.png", NSUUID.UUID.UUIDString]];
        unsigned char orphanBytes[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 'o', 'r', 'p', 'h'}, usedBytes[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 'u', 's', 'e', 'd'};
        if (withImage && [[NSData dataWithBytes:orphanBytes length:sizeof orphanBytes] writeToFile:orphanPath atomically:YES] && [[NSData dataWithBytes:usedBytes length:sizeof usedBytes] writeToFile:usedPath atomically:YES]) {
            NSString *(^ImageXML)(NSString *) = ^NSString *(NSString *path) { return [NSString stringWithFormat:@"<RVImageElement source=\"file://%@\"/>", [path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]]; };
            Check([[engine uploadMediaForDocuments:@[Doc([ImageXML(orphanPath) stringByAppendingString:ImageXML(usedPath)])]][@"registered"] integerValue] == 2, @"orphan test images registered");
            NSDictionary *admin = Admin();
            NSDictionary *orphans = nil;
            for (int round = 0; round < 20; round++) {
                orphans = [web request:@"/api/admin/orphans" method:@"GET" body:nil headers:admin];
                if ([orphans[@"remaining"] integerValue] == 0) break;
                Post(@"/api/admin/orphans", @{@"index": @YES}, admin);
            }
            NSArray *candidatePaths = [orphans[@"candidates"] valueForKey:@"path"];
            Check([candidatePaths containsObject:orphanPath] && [candidatePaths containsObject:usedPath] && ![candidatePaths containsObject:imagePath], @"orphan candidates exclude images any server document uses");
            Check([Post(@"/api/admin/orphans", @{@"trash": @[orphanPath, usedPath]}, admin)[@"trashed"] integerValue] == 2, @"orphans trashed on the server");
            Check([Post(@"/api/admin/orphans", @{@"purge": @[orphanPath]}, admin)[@"purged"] integerValue] == 1, @"image trash emptied before the mac applies");
            NSData *hymn = [NSData dataWithContentsOfFile:Local(@"오 신실하신 주")];
            Check([Doc([@"찬양 1 " stringByAppendingString:ImageXML(usedPath)]) writeToFile:Local(@"오 신실하신 주") atomically:YES], @"mac document starts using a trashed image");
            rows = Sync(); actions = RowNamed(rows, @"서버 휴지통 정리");
            Check([actions[@"status"] isEqual:@"actions"] && [actions[@"bulk"] boolValue] && [actions[@"imageTrashes"] count] == 1 && [actions[@"imageTrashes"][0][@"path"] isEqual:orphanPath], @"server-trashed image waits in the bulk cleanup row");
            Check([[RowNamed(rows, @"문서 정리(서버)")[@"actionHolds"] valueForKey:@"path"] containsObject:usedPath], @"image still used on the mac is held");
            Check([NSFileManager.defaultManager fileExistsAtPath:orphanPath], @"compare does not trash images");
            result = [engine apply:@[actions]];
            Check([result[@"failed"] count] == 0 && ![NSFileManager.defaultManager fileExistsAtPath:orphanPath] && [NSFileManager.defaultManager fileExistsAtPath:[trashBin stringByAppendingPathComponent:orphanPath.lastPathComponent]], @"orphan image moved to the trash");
            Check([NSFileManager.defaultManager fileExistsAtPath:usedPath], @"held image stays");
            Check([hymn writeToFile:Local(@"오 신실하신 주") atomically:YES], @"mac document restored");
            [NSFileManager.defaultManager removeItemAtPath:usedPath error:NULL];
            rows = Sync();
            Check(RowNamed(rows, @"서버 휴지통 정리") == nil && RowNamed(rows, @"문서 정리(서버)") == nil, @"nothing left once the held image is gone");
        }

        // 19. 웹에서 예배를 휴지통에: [적용] 때 그 노드만 뺀다. 꺼내면 서버에 새로 생긴 예배로 다시 받는다.
        NSData *n1Raw = [YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"raw"] dataUsingEncoding:NSUTF8StringEncoding];
        Post([NSString stringWithFormat:@"/api/playlists/%@/trash?node=N2", libraryID], @{}, LibraryTag());
        rows = Sync(); n2 = RowNamed(rows, @"수요예배");
        Check([n2[@"status"] isEqual:@"trash"], @"server trash shown, not applied");
        Check(YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2") != nil, @"compare leaves the node");
        result = [engine apply:@[n2]];
        Check(YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2") == nil && [[YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"raw"] dataUsingEncoding:NSUTF8StringEncoding] isEqual:n1Raw], @"only the trashed node removed");
        Post([NSString stringWithFormat:@"/api/playlists/%@/untrash?node=N2", libraryID], @{}, LibraryTag());
        rows = Sync(); n2 = RowNamed(rows, @"수요예배");
        Check([n2[@"status"] isEqual:@"receive"] && [n2[@"serverNew"] boolValue] && ![n2[@"macDeleted"] boolValue], @"restored service comes back as new");
        result = [engine apply:@[n2]];
        Check(YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2") != nil, @"restored node received");

        // 20. PP6에서 만든 예배는 서버에 없을 때만 더한다. Mac에서 지운 예배는 기본으로 되살리지 않는다.
        NSString *youth = [NSString stringWithFormat:@"<RVPlaylistNode UUID=\"N3\" displayName=\"청년 예배\">\n%@    </RVPlaylistNode>", Cue(@"C-Y1", @"첫화면", docs)];
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N3", youth) writeToFile:playlistURL.path atomically:YES], @"mac creates a service");
        rows = Sync();
        Check([RowNamed(rows, @"청년 예배")[@"status"] isEqual:@"macNew"], @"mac-only service detected");
        up = [engine upload:rows];
        Check([up[@"uploaded"] containsObject:@"청년 예배"] && [up[@"failed"] count] == 0, @"mac service added to the server");
        rows = Sync();
        Check([RowNamed(rows, @"청년 예배")[@"status"] isEqual:@"same"], @"same after adding");
        Check([YBPlaylistRemoving(YBReadPlaylist(playlistURL), @"N3") writeToFile:playlistURL.path atomically:YES], @"mac deletes the service");
        rows = Sync(); NSDictionary *n3 = RowNamed(rows, @"청년 예배");
        Check([n3[@"status"] isEqual:@"receive"] && [n3[@"macDeleted"] boolValue], [NSString stringWithFormat:@"mac-deleted service is marked, not resurrected by default: %@ %@ %@ local=%@", n3[@"status"], n3[@"macDeleted"], n3[@"reason"], [YBPlaylistNodes(YBReadPlaylist(playlistURL)) valueForKey:@"id"]]);

        // 21. 예배 이름: 웹에서 바꾸면 받고, Mac에서 바꾸면 올린다.
        NSDictionary *webN1 = Plan();
        Post([NSString stringWithFormat:@"/api/playlists/%@/rename?node=N1", libraryID], @{@"name": @"주일 1부", @"baseNodeHash": webN1[@"playlist"][@"sha256"]}, nil);
        rows = Sync(); n1 = RowNamed(rows, @"주일 1부");
        Check([n1[@"status"] isEqual:@"receive"] && [n1[@"renamedFrom"] isEqual:@"1부 예배"], @"server service rename received");
        result = [engine apply:@[n1]];
        Check([YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"name"] isEqual:@"주일 1부"], @"local service renamed");
        // 22. 마지막 적용 되돌리기: 21번의 서버 이름 받기를 되돌리면 Mac 이름이 돌아오고, 다음 비교는 받을 것으로 보인다(올리지 않는다).
        Check([engine lastApply] != nil, @"last apply recorded");
        NSDictionary *undone = [engine undoLastApply];
        Check([undone[@"restored"] containsObject:@"재생목록"] && [undone[@"skipped"] count] == 0, [NSString stringWithFormat:@"undo restored the playlist: %@", undone]);
        Check([YBPlaylistNode(YBReadPlaylist(playlistURL), @"N1")[@"name"] isEqual:@"1부 예배"], @"local name back");
        rows = Sync(); n1 = RowNamed(rows, @"주일 1부");
        Check([n1[@"status"] isEqual:@"receive"] && ![n1[@"macRenamed"] boolValue], [NSString stringWithFormat:@"undone apply shows as receivable again: %@ %@", n1[@"status"], n1[@"macRenamed"]]);
        Check([engine lastApply] == nil, @"only one level of undo");

        NSString *n2Raw = YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2")[@"raw"];
        NSString *renamedN2 = [n2Raw stringByReplacingOccurrencesOfString:@"displayName=\"수요예배\"" withString:@"displayName=\"수요 저녁\""];
        Check(![renamedN2 isEqual:n2Raw] && [YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N2", renamedN2) writeToFile:playlistURL.path atomically:YES], @"mac renames a service");
        rows = Sync(); n2 = RowNamed(rows, @"수요예배");
        Check([n2[@"status"] isEqual:@"mac"] && [n2[@"macRenamed"] boolValue], @"mac service rename detected");
        up = [engine upload:rows];
        Check([up[@"failed"] count] == 0, @"mac rename uploaded");
        rows = Sync();
        Check([RowNamed(rows, @"수요 저녁")[@"status"] isEqual:@"same"], @"server follows the mac rename");

        // 23. 전체 확인: Mac에서 지운 문서·같은 이름 다른 내용·이미지 보충 후보를 목록으로만 만들고, 정리 창 버튼으로 처리한다.
        Check([NSFileManager.defaultManager removeItemAtPath:Local(@"새 찬양") error:NULL], @"mac deletes a document");
        Check([Doc(@"Mac의 광고") writeToFile:Local(@"광고 보관") atomically:YES], @"same name, different content");
        NSDictionary *full = [engine fullCheck];
        Check([[full[@"macDeleted"] valueForKey:@"path"] containsObject:@"새 찬양.pro6"], [NSString stringWithFormat:@"mac-deleted document listed: %@", full[@"macDeleted"]]);
        Check([[full[@"collisions"] valueForKey:@"path"] isEqual:@[@"광고 보관.pro6"]], [NSString stringWithFormat:@"collision listed: %@", full[@"collisions"]]);
        Check([NSFileManager.defaultManager fileExistsAtPath:Local(@"새 찬양")] == NO && [[NSData dataWithContentsOfFile:Local(@"광고 보관")] isEqual:Doc(@"Mac의 광고")], @"full check changes nothing");
        if (withImage) Check([[full[@"imageFill"] valueForKey:@"path"] containsObject:imagePath], @"missing image listed for fill");
        [engine trashOnServer:@"새 찬양.pro6"];
        NSString *songID = [engine.receipt ledger:@"새 찬양.pro6"][@"id"];
        Check([[web request:[@"/api/documents/" stringByAppendingString:songID] method:@"GET" body:nil headers:nil][@"document"][@"state"] isEqual:@"trashed"] && ![[[engine lastFullCheck][@"macDeleted"] valueForKey:@"path"] containsObject:@"새 찬양.pro6"], @"mac-deleted document sent to the server trash on request");
        NSString *numbered = [engine keepBothNumbered:@"광고 보관.pro6"];
        Check([numbered isEqual:@"광고 보관 2.pro6"] && [[NSData dataWithContentsOfFile:Local(@"광고 보관 2")] isEqual:Doc(@"Mac의 광고")] && [[NSData dataWithContentsOfFile:Local(@"광고 보관")] isEqual:Doc(@"무관한 광고")], @"numbered: both kept");
        Check(ServerDoc(@"광고 보관 2.pro6") != nil && [engine numberedLog].count == 1, @"numbered copy on the server and logged");
        if (withImage) {
            [engine fetchImage:@{@"path": imagePath, @"sha": YBHash([NSData dataWithBytes:png length:sizeof png])}];
            Check([[NSData dataWithContentsOfFile:imagePath] isEqual:[NSData dataWithBytes:png length:sizeof png]], @"image filled from the server");
            [NSFileManager.defaultManager removeItemAtPath:imagePath error:NULL];
        }

        // 23-1. 재생목록 밖의 새 서버 문서도 전체 확인에서 찾고 문서·이미지만 받는다.
        NSString *standalone = @"웹 악보 단독.pro6";
        NSData *standaloneBytes = Doc(imageXML), *orderBeforeReceive = YBReadPlaylist(playlistURL);
        [web upload:standaloneBytes path:standalone previous:nil];
        NSDictionary *archivedStandalone = [web upload:Doc(@"보관 문서") path:@"웹 보관 단독.pro6" previous:nil];
        [web request:[NSString stringWithFormat:@"/api/documents/%@/state", archivedStandalone[@"id"]] method:@"POST" body:[NSJSONSerialization dataWithJSONObject:@{@"action": @"archive"} options:0 error:NULL] headers:@{@"Content-Type": @"application/json"}];
        full = [engine fullCheck];
        Check([[full[@"serverOnly"] valueForKey:@"path"] containsObject:standalone] && ![[full[@"serverOnly"] valueForKey:@"path"] containsObject:@"웹 보관 단독.pro6"] && ![[full[@"serverOnly"] valueForKey:@"path"] containsObject:@"새 찬양.pro6"], @"whole check finds new active server documents, excludes archived and trashed");
        // Mac에 없던 문서·그림만 새로 만들므로 PP6가 켜져 있어도 받는다. 같은 이름 Mac 파일이 생겼으면 덮지 않는다.
        engine.presenterRunning = ^BOOL { return YES; }; BOOL receiveBlocked = NO;
        NSString *lastApplyBefore = [engine.receipt value:@"lastApplyID"];
        [Doc(@"검사 후 생긴 Mac 파일") writeToFile:Local(@"웹 악보 단독") atomically:YES];
        @try { [engine receiveNewServerDocument:standalone]; } @catch (NSException *e) { receiveBlocked = YES; }
        Check(receiveBlocked && [[NSData dataWithContentsOfFile:Local(@"웹 악보 단독")] isEqual:Doc(@"검사 후 생긴 Mac 파일")], @"standalone receive never overwrites a new local collision");
        [NSFileManager.defaultManager removeItemAtPath:Local(@"웹 악보 단독") error:NULL];
        [engine receiveNewServerDocument:standalone];
        engine.presenterRunning = ^BOOL { return NO; };
        Check([[NSData dataWithContentsOfFile:Local(@"웹 악보 단독")] isEqual:standaloneBytes] && [YBReadPlaylist(playlistURL) isEqual:orderBeforeReceive], @"standalone document received while PP6 runs, without playlist edits");
        Check([[engine.receipt value:@"lastApplyID"] ?: @"" isEqual:lastApplyBefore ?: @""], @"a new-files-only receive keeps the last apply undoable");
        if (withImage) Check([[NSData dataWithContentsOfFile:imagePath] isEqual:[NSData dataWithBytes:png length:sizeof png]], @"standalone receive includes referenced image");
        Check(![[[engine lastFullCheck][@"serverOnly"] valueForKey:@"path"] containsObject:standalone], @"received standalone row disappears");
        [NSFileManager.defaultManager removeItemAtPath:Local(@"웹 악보 단독") error:NULL];
        full = [engine fullCheck];
        Check(![[full[@"serverOnly"] valueForKey:@"path"] containsObject:standalone] && [[full[@"macDeleted"] valueForKey:@"path"] containsObject:standalone], @"previously received then deleted document is not classified as new");
        [engine trashOnServer:standalone];
        // 서버에만 있는 문서를 받지 않고 정리 창에서 서버 휴지통으로 보낸다. 이미 휴지통이면 서버에 묻지 않고 목록에서만 뺀다.
        NSString *unwanted = @"웹 단독 버릴 것.pro6";
        [web upload:Doc(@"버릴 문서") path:unwanted previous:nil];
        full = [engine fullCheck];
        Check([[full[@"serverOnly"] valueForKey:@"path"] containsObject:unwanted], @"unwanted server-only document listed");
        [engine trashOnServer:unwanted];
        Check(![[[engine lastFullCheck][@"serverOnly"] valueForKey:@"path"] containsObject:unwanted] && [[engine.receipt ledger:unwanted][@"state"] isEqual:@"trashed"] && ![NSFileManager.defaultManager fileExistsAtPath:Local(@"웹 단독 버릴 것")], @"server-only document sent to the server trash leaves the list without touching the Mac");
        BOOL trashAgainFailed = NO; @try { [engine trashOnServer:unwanted]; } @catch (NSException *e) { trashAgainFailed = YES; }
        Check(!trashAgainFailed, @"a document already in the server trash is only dropped from the list");
        full = [engine fullCheck];
        Check(![[full[@"serverOnly"] valueForKey:@"path"] containsObject:unwanted], @"trashed server-only document stays out of the next whole check");
        if (withImage) [NSFileManager.defaultManager removeItemAtPath:imagePath error:NULL];

        // 24. 받을 예배가 가리키는, 이력 없는 다른 내용: [적용]해도 Mac 파일을 그대로 두고 정리 창으로 보낸다(번호를 붙이거나 덮지 않는다).
        Check([Doc(@"Mac 봉헌") writeToFile:Local(@"봉헌") atomically:YES], @"mac-only offering");
        [web upload:Doc(@"웹 봉헌") path:@"봉헌.pro6" previous:nil];
        NSDictionary *n2Plan = [web request:[NSString stringWithFormat:@"/api/playlists/%@/plan?node=N2", libraryID] method:@"GET" body:nil headers:nil];
        NSString *n2XML = n2Plan[@"playlist"][@"xml"]; NSRange close = [n2XML rangeOfString:@"</RVPlaylistNode>" options:NSBackwardsSearch];
        NSString *withOffering = [n2XML stringByReplacingCharactersInRange:NSMakeRange(close.location, 0) withString:Cue(@"C-W2", @"봉헌", docs)];
        [web request:[NSString stringWithFormat:@"/api/playlists/%@/nodes?node=N2", libraryID] method:@"PUT" body:[NSJSONSerialization dataWithJSONObject:@{@"xml": withOffering, @"baseNodeHash": n2Plan[@"playlist"][@"sha256"]} options:0 error:NULL] headers:@{@"Content-Type": @"application/json", @"X-YebaeOn-Sync": @"2"}];
        rows = Sync(); n2 = RowNamed(rows, @"수요 저녁");
        Check([n2[@"status"] isEqual:@"receive"] && [n2[@"macChangedReasons"][@"봉헌.pro6"] isEqual:@"technical"], [NSString stringWithFormat:@"name collision in a service: %@ %@", n2[@"status"], n2[@"macChangedReasons"]]);
        result = [engine apply:@[n2]];
        Check([result[@"held"] isEqual:@[@"봉헌.pro6"]] && [[NSData dataWithContentsOfFile:Local(@"봉헌")] isEqual:Doc(@"Mac 봉헌")] && ![NSFileManager.defaultManager fileExistsAtPath:Local(@"봉헌 2")], [NSString stringWithFormat:@"no-history difference held: %@", result]);
        Check([[[engine lastFullCheck][@"collisions"] valueForKey:@"path"] containsObject:@"봉헌.pro6"], @"held document listed for the organizer");
        NSString *offeringCue = nil;
        for (NSDictionary *cue in YBPlaylistNode(YBReadPlaylist(playlistURL), @"N2")[@"items"]) if ([cue[@"attrs"][@"filePath"] hasSuffix:@"봉헌.pro6"]) offeringCue = cue[@"attrs"][@"filePath"];
        Check(offeringCue != nil, @"service order still applied");

        // 25. 이미지 참조 표기만 다른 첫 대조: PP6가 다시 저장한 `file://…%20…`과 서버의 평문 경로는 같은 내용이다(정리 창에 올리지 않고 영수증에 적는다).
        //     경로 자체가 다르면 여전히 다른 내용이다.
        NSString *urlForm = @"<media source=\"file:///Users/Shared/Renewed%20Vision%20Media/Images/%EC%B0%AC%EC%96%91%20%EB%B0%B0%EA%B2%BD.jpg\"/>";
        NSString *plainForm = @"<media source=\"/Users/Shared/Renewed Vision Media/Images/찬양 배경.jpg\"/>";
        NSString *otherForm = @"<media source=\"/Users/Shared/Renewed Vision Media/Images/다른 배경.jpg\"/>";
        Check([Doc([@"경로 찬양" stringByAppendingString:urlForm]) writeToFile:Local(@"경로 찬양") atomically:YES], @"mac copy with a file URL image");
        Check([Doc([@"경로 다름" stringByAppendingString:urlForm]) writeToFile:Local(@"경로 다름") atomically:YES], @"mac copy with another image");
        [web upload:Doc([@"경로 찬양" stringByAppendingString:plainForm]) path:@"경로 찬양.pro6" previous:nil];
        [web upload:Doc([@"경로 다름" stringByAppendingString:otherForm]) path:@"경로 다름.pro6" previous:nil];
        //     macOS 파일 이름에서 온 자모가 풀린 경로(NFD)와 조합된 경로(NFC)도 같은 내용이다.
        NSString *nfdForm = [@"<media source=\"/Users/Shared/Renewed Vision Media/Images/찬양 배경.jpg\"/>" decomposedStringWithCanonicalMapping];
        Check([Doc([@"경로 자모" stringByAppendingString:urlForm]) writeToFile:Local(@"경로 자모") atomically:YES], @"mac copy for the NFD case");
        [web upload:Doc([@"경로 자모" stringByAppendingString:nfdForm]) path:@"경로 자모.pro6" previous:nil];
        Sync();
        full = [engine fullCheck];
        Check(![[full[@"collisions"] valueForKey:@"path"] containsObject:@"경로 자모.pro6"] && [full[@"remembered"] integerValue] >= 2, [NSString stringWithFormat:@"NFD and NFC paths are the same content: %@", full]);
        NSArray *collided = [full[@"collisions"] valueForKey:@"path"];
        Check(![collided containsObject:@"경로 찬양.pro6"] && [engine.receipt document:@"경로 찬양.pro6"] != nil, [NSString stringWithFormat:@"file URL and plain path are the same content: %@", collided]);
        Check([collided containsObject:@"경로 다름.pro6"], [NSString stringWithFormat:@"a different image path still differs: %@", collided]);

        // 26. RTF 표기만 다른 첫 대조: PP6가 다시 저장한 꼴(XML 선언 없음, \uc1 없음, 빈 글상자에 서식 없음)과
        //     정리본 도구가 쓴 꼴은 같은 내용이다. 글자 크기를 바꾼 것은 여전히 다른 내용이다.
        NSString *head = @"{\\rtf1\\ansi\\ansicpg949\\cocoartf1561\\cocoasubrtf600\n{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;}\n{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n\\pard\\pardeftab720\\slleading460\\qc\\partightenfactor0\n\n";
        NSString *macText = [head stringByAppendingString:@"\\f0\\b\\fs220 \\cf1 \\outl0\\strokewidth-100 \\strokec0 Holy\\\nHoly}"];
        NSString *toolText = [head stringByAppendingString:@"\\f0\\b\\fs220 \\cf1 \\outl0\\strokewidth-100 \\strokec0 \\uc1 Holy\\\nHoly}"];
        NSString *biggerText = [head stringByAppendingString:@"\\f0\\b\\fs240 \\cf1 \\outl0\\strokewidth-100 \\strokec0 \\uc1 Holy\\\nHoly}"];
        NSString *macEmpty = @"{\\rtf1\\ansi\\ansicpg949\\cocoartf1561\\cocoasubrtf600\n{\\fonttbl}\n{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n}";
        NSString *toolEmpty = [head stringByAppendingString:@"\\f0\\b\\fs220 \\cf1 \\outl0\\strokewidth-100 \\strokec0 \\uc1 }"];
        Check([RTFDoc(@"", @[macText, macEmpty]) writeToFile:Local(@"서식 찬양") atomically:YES], @"PP6-saved RTF on the mac");
        Check([RTFDoc(@"", @[macText, macEmpty]) writeToFile:Local(@"서식 크기") atomically:YES], @"PP6-saved RTF for the size case");
        [web upload:RTFDoc(@"<?xml version='1.0' encoding='utf-8'?>\n", @[toolText, toolEmpty]) path:@"서식 찬양.pro6" previous:nil];
        [web upload:RTFDoc(@"<?xml version='1.0' encoding='utf-8'?>\n", @[biggerText, toolEmpty]) path:@"서식 크기.pro6" previous:nil];
        Sync();
        full = [engine fullCheck];
        collided = [full[@"collisions"] valueForKey:@"path"];
        Check(![collided containsObject:@"서식 찬양.pro6"] && [engine.receipt document:@"서식 찬양.pro6"] != nil, [NSString stringWithFormat:@"RTF notation differences are the same content: %@", collided]);
        Check([collided containsObject:@"서식 크기.pro6"], [NSString stringWithFormat:@"a font size change still differs: %@", collided]);

        // 26-1. 그림 요소 칠 색: Studio가 쓴 빈 값과 PP6가 저장하며 채운 "0 0 0 0"은 같은 내용이다. 다른 색은 여전히 다르다.
        Check([Doc(@"<RVImageElement source=\"a.jpg\" fillColor=\"0 0 0 0\"/>") writeToFile:Local(@"칠 같음") atomically:YES], @"PP6-saved image fill on the mac");
        Check([Doc(@"<RVImageElement source=\"a.jpg\" fillColor=\"1 0 0 1\"/>") writeToFile:Local(@"칠 다름") atomically:YES], @"coloured image fill on the mac");
        [web upload:Doc(@"<RVImageElement source=\"a.jpg\" fillColor=\"\"/>") path:@"칠 같음.pro6" previous:nil];
        [web upload:Doc(@"<RVImageElement source=\"a.jpg\" fillColor=\"\"/>") path:@"칠 다름.pro6" previous:nil];
        Sync();
        full = [engine fullCheck];
        collided = [full[@"collisions"] valueForKey:@"path"];
        Check(![collided containsObject:@"칠 같음.pro6"] && [engine.receipt document:@"칠 같음.pro6"] != nil, [NSString stringWithFormat:@"an empty image fill equals PP6's 0 0 0 0: %@", collided]);
        Check([collided containsObject:@"칠 다름.pro6"], [NSString stringWithFormat:@"a real image fill colour still differs: %@", collided]);

        // 27. 차이 창 읽기: PP6가 저장한 그룹 여러 개 문서(XML 선언 없음)도 장마다 자기 요소만 읽는다.
        NSString *(^Box)(NSString *) = ^NSString *(NSString *text) {
            return [NSString stringWithFormat:@"<RVTextElement displayName=\"Default\"><RVRect3D rvXMLIvarName=\"position\">{0 0 0 10 10}</RVRect3D><NSString rvXMLIvarName=\"RTFData\">%@</NSString></RVTextElement>", [[[head stringByAppendingFormat:@"\\f0 %@}", text] dataUsingEncoding:NSASCIIStringEncoding] base64EncodedStringWithOptions:0]]; };
        NSString *(^Slide)(NSString *, BOOL) = ^NSString *(NSString *text, BOOL background) {
            NSString *cue = background ? @"<RVMediaCue rvXMLIvarName=\"backgroundMediaCue\"><RVImageElement source=\"file:///Users/Shared/a.jpg\"><RVRect3D rvXMLIvarName=\"position\">{0 0 0 0 0}</RVRect3D></RVImageElement></RVMediaCue>" : @"";
            return [NSString stringWithFormat:@"<RVDisplaySlide UUID=\"%@\"><array rvXMLIvarName=\"cues\"></array>%@<array rvXMLIvarName=\"displayElements\">%@</array></RVDisplaySlide>", NSUUID.UUID.UUIDString, cue, Box(text)]; };
        NSString *grouped = [NSString stringWithFormat:@"<RVPresentationDocument versionNumber=\"600\" width=\"1920\" height=\"1080\"><array rvXMLIvarName=\"groups\"><RVSlideGrouping name=\"\"><array rvXMLIvarName=\"slides\">%@</array></RVSlideGrouping><RVSlideGrouping name=\"Verse 1\"><array rvXMLIvarName=\"slides\">%@%@</array></RVSlideGrouping></array><array rvXMLIvarName=\"arrangements\"></array></RVPresentationDocument>", Slide(@"One", YES), Slide(@"Two", NO), Slide(@"Three", YES)];
        NSDictionary *parsed = PP6ParseDocumentData([grouped dataUsingEncoding:NSUTF8StringEncoding], @"grouped.pro6", @[], @{}, @[], @{}, YES);
        NSMutableArray *perSlide = [NSMutableArray array];
        for (NSDictionary *group in parsed[@"groups"]) for (NSDictionary *slide in group[@"slides"]) [perSlide addObject:[NSString stringWithFormat:@"%lu/%lu", (unsigned long)[slide[@"texts"] count], (unsigned long)[slide[@"media"] count]]];
        Check([perSlide isEqual:@[@"1/1", @"1/0", @"1/1"]], [NSString stringWithFormat:@"each slide reads only its own elements: %@ %@", perSlide, parsed[@"parseError"] ?: @""]);

        // 28. 외부 참조 그림 가져오기: 그림을 YebaeOn/<문서이름>-1.png로 복사하고 문서 경로를 바꿔 서버에도 올린다. 원래 그림은 그대로.
        if (withImage) {
            NSString *outside = [area stringByAppendingPathComponent:@"바탕화면/포스터.png"];
            [NSFileManager.defaultManager createDirectoryAtPath:outside.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
            Check([[NSData dataWithBytes:png length:sizeof png] writeToFile:outside atomically:YES], @"outside image");
            NSString *docName = [NSString stringWithFormat:@"외부 그림 %@", [NSUUID.UUID.UUIDString substringToIndex:6]];
            Check([Doc([NSString stringWithFormat:@"<RVImageElement source=\"%@\"/>", [NSURL fileURLWithPath:outside].absoluteString]) writeToFile:Local(docName) atomically:YES], @"document with an outside image");
            [engine uploadNew];
            NSString *docPath = [docName stringByAppendingString:@".pro6"];
            NSDictionary *imported = [engine importExternal:@{@"path": docPath, @"references": @[outside.precomposedStringWithCanonicalMapping]}];
            NSString *copied = [NSString stringWithFormat:@"/Users/Shared/Renewed Vision Media/YebaeOn/%@-1.png", docName];
            NSString *serverText = [[NSString alloc] initWithData:[engine serverBytes:docPath] encoding:NSUTF8StringEncoding];
            Check([imported[@"copied"] integerValue] == 1 && [imported[@"uploaded"] boolValue] && [NSFileManager.defaultManager fileExistsAtPath:copied] && [NSFileManager.defaultManager fileExistsAtPath:outside], [NSString stringWithFormat:@"outside image copied: %@", imported]);
            Check([serverText containsString:@"YebaeOn/"] && ![serverText containsString:@"%EB%B0%94%ED%83%95"] && ![serverText containsString:outside], [NSString stringWithFormat:@"server copy points at the copied image: %@", serverText]);
            NSArray *paths = [web request:@"/api/media/paths" method:@"GET" body:nil headers:nil][@"paths"];
            Check([[paths valueForKey:@"path"] containsObject:copied.precomposedStringWithCanonicalMapping], @"copied image registered");
            [NSFileManager.defaultManager removeItemAtPath:copied error:NULL];
            [NSFileManager.defaultManager removeItemAtPath:copied.decomposedStringWithCanonicalMapping error:NULL];
        }

        // 29. 번호 사본 지우기: 23번의 `광고 보관 2`를 Mac 휴지통·서버 휴지통으로 보내고 기록을 지운다. 재생목록이 가리키면 하지 않는다.
        NSDictionary *numberedItem = [engine numberedLog].firstObject;
        NSString *playlistText = [[NSString alloc] initWithData:YBReadPlaylist(playlistURL) encoding:NSUTF8StringEncoding] ?: @"";
        BOOL referenced = [playlistText containsString:@"광고 보관 2"] || [playlistText containsString:[@"광고 보관 2" stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]];
        BOOL removeRefused = NO; @try { [engine removeNumbered:numberedItem]; } @catch (NSException *e) { removeRefused = [e.reason containsString:@"재생목록"]; }
        if (referenced) Check(removeRefused && [NSFileManager.defaultManager fileExistsAtPath:Local(@"광고 보관 2")], @"numbered copy still used by the playlist is kept");
        else {
            NSString *numberedID = [engine.receipt ledger:@"광고 보관 2.pro6"][@"id"];
            Check(!removeRefused && ![NSFileManager.defaultManager fileExistsAtPath:Local(@"광고 보관 2")] && [NSFileManager.defaultManager fileExistsAtPath:Local(@"광고 보관")], @"numbered copy moved to the Mac trash, original kept");
            Check([[web request:[@"/api/documents/" stringByAppendingString:numberedID] method:@"GET" body:nil headers:nil][@"document"][@"state"] isEqual:@"trashed"] && [engine numberedLog].count == 0, @"numbered copy trashed on the server and log cleared");
        }

        // 30. 오른쪽 클릭 강제 동작: Mac에서 지우기는 macOS 휴지통으로 옮기고 백업을 남긴다(서버는 그대로).
        Check([Doc(@"강제 지움") writeToFile:Local(@"강제 지움") atomically:YES], @"document to trash on the mac");
        [engine trashOnMac:@"강제 지움.pro6"];
        Check(![NSFileManager.defaultManager fileExistsAtPath:Local(@"강제 지움")] && [NSFileManager.defaultManager fileExistsAtPath:[trashBin stringByAppendingPathComponent:@"강제 지움.pro6"]], @"forced mac trash moves the file to the trash");

        // 31. [적용]이 예배에 든 Mac 새 문서도 올린다. 서버는 경로로 예배 항목과 잇는다.
        NSString *(^ServiceXML)(NSString *, NSString *, NSArray *) = ^NSString *(NSString *uuid, NSString *name, NSArray *cues) {
            NSMutableString *xml = [NSMutableString stringWithFormat:@"<RVPlaylistNode UUID=\"%@\" displayName=\"%@\">\n", uuid, name];
            for (NSArray *cue in cues) [xml appendString:Cue(cue[0], cue[1], docs)];
            [xml appendString:@"    </RVPlaylistNode>"];
            return xml;
        };
        BOOL (^Missing)(NSDictionary *) = ^BOOL (NSDictionary *row) { return [[row[@"plan"][@"items"] valueForKey:@"issue"] containsObject:@"missing"]; };
        //   a. 서버 예배가 Mac에만 있는 문서(이미지 포함)를 가리킨다: 줄은 mac(올리기 대기), [적용]으로 문서·이미지가 서버에 생긴다.
        Post([NSString stringWithFormat:@"/api/playlists/%@/nodes?node=N4", libraryID], @{@"xml": ServiceXML(@"N4", @"블레싱데이", @[@[@"C-B1", @"블레싱 새 곡"]])}, @{@"X-YebaeOn-Sync": @"2"});
        rows = Sync(); NSDictionary *n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"receive"] && [n4[@"serverNew"] boolValue] && [n4[@"macNewDocuments"] count] == 0, [NSString stringWithFormat:@"server service whose document is on neither side: %@ %@", n4[@"status"], n4[@"macNewDocuments"]]);
        [engine apply:@[n4]];
        Check(YBPlaylistNode(YBReadPlaylist(playlistURL), @"N4") != nil, @"service received before the Mac document exists");
        NSString *blessImage = withImage ? [mediaDir stringByAppendingPathComponent:[NSString stringWithFormat:@"sync2-bless-%@.png", NSUUID.UUID.UUIDString]] : nil;
        if (blessImage) { NSMutableData *pngBytes = [NSMutableData dataWithBytes:png length:sizeof png]; [pngBytes appendData:[blessImage dataUsingEncoding:NSUTF8StringEncoding]]; Check([pngBytes writeToFile:blessImage atomically:YES], @"image for the new Mac document"); }
        NSString *blessXML = blessImage ? [NSString stringWithFormat:@"블레싱 <RVImageElement source=\"file:///Users/Shared/Renewed%%20Vision%%20Media/YebaeOn/%@\"/>", blessImage.lastPathComponent] : @"블레싱";
        Check([Doc(blessXML) writeToFile:Local(@"블레싱 새 곡") atomically:YES], @"new document made on the Mac");
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"mac"] && [n4[@"macNewDocuments"] isEqual:@[@"블레싱 새 곡.pro6"]] && [n4[@"missingServer"] integerValue] == 0, [NSString stringWithFormat:@"new Mac document waits for apply: %@ %@ %@", n4[@"status"], n4[@"macNewDocuments"], n4[@"missingServer"]]);
        NSDictionary *synced = [engine syncRows:@[n4] forced:nil automatic:NO];
        Check([synced[@"created"][@"created"] isEqual:@[@"블레싱 새 곡.pro6"]] && [synced[@"upload"][@"failed"] count] == 0, [NSString stringWithFormat:@"apply uploads the new document: %@", synced]);
        Check([ServerDoc(@"블레싱 새 곡.pro6")[@"version"] isEqual:@1], @"server has the new document");
        if (blessImage) Check([[[web request:@"/api/media/paths" method:@"GET" body:nil headers:nil][@"paths"] valueForKey:@"path"] containsObject:blessImage], @"its image uploaded and registered");
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"same"] && !Missing(n4), [NSString stringWithFormat:@"same after the upload, nothing missing: %@", n4[@"status"]]);
        synced = [engine syncRows:@[n4] forced:nil automatic:NO];
        Check(synced[@"created"] == nil && synced[@"upload"] == nil && synced[@"apply"] == nil, [NSString stringWithFormat:@"applying again uploads nothing: %@", synced]);

        //   b. Mac에서 만든 예배 + 새 문서: [적용] 한 번에 예배와 문서가 둘 다 올라간다.
        Check([Doc(@"블레싱 셋째") writeToFile:Local(@"블레싱 셋째") atomically:YES], @"second new Mac document");
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N5", ServiceXML(@"N5", @"2026 블레싱데이", @[@[@"C-B5", @"블레싱 셋째"]])) writeToFile:playlistURL.path atomically:YES], @"mac creates a service with a new document");
        rows = Sync(); NSDictionary *n5 = RowNamed(rows, @"2026 블레싱데이");
        Check([n5[@"status"] isEqual:@"macNew"] && [n5[@"macNewDocuments"] isEqual:@[@"블레싱 셋째.pro6"]], [NSString stringWithFormat:@"mac service lists its new document: %@ %@", n5[@"status"], n5[@"macNewDocuments"]]);
        synced = [engine syncRows:@[n5] forced:nil automatic:NO];
        Check([synced[@"upload"][@"uploaded"] containsObject:@"2026 블레싱데이"] && [synced[@"created"][@"created"] isEqual:@[@"블레싱 셋째.pro6"]], [NSString stringWithFormat:@"service and document uploaded together: %@", synced]);
        rows = Sync(); n5 = RowNamed(rows, @"2026 블레싱데이");
        Check([n5[@"status"] isEqual:@"same"] && !Missing(n5), [NSString stringWithFormat:@"mac service same with nothing missing: %@", n5[@"status"]]);

        //   c. 서버 휴지통에 있는 경로(장부 trashed)는 Mac에 파일이 있어도 새 문서가 아니다.
        Check([Doc(@"찬양 2") writeToFile:Local(@"새 찬양") atomically:YES], @"mac file for a server-trashed path");
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N6", ServiceXML(@"N6", @"휴지통 곡 예배", @[@[@"C-T1", @"새 찬양"]])) writeToFile:playlistURL.path atomically:YES], @"mac service pointing at a trashed path");
        rows = Sync();
        Check([RowNamed(rows, @"휴지통 곡 예배")[@"macNewDocuments"] count] == 0, @"a server-trashed path is not uploaded");
        Check([YBPlaylistRemoving(YBReadPlaylist(playlistURL), @"N6") writeToFile:playlistURL.path atomically:YES] && [NSFileManager.defaultManager removeItemAtPath:Local(@"새 찬양") error:NULL], @"cleanup");

        //   d. Mac에서 서버 예배에 새 문서를 끼우고 PP6 종료 뒤 자동 올리기: 문서는 한 번만 생긴다(버전 1).
        Check([Doc(@"블레싱 둘째") writeToFile:Local(@"블레싱 둘째") atomically:YES], @"new document added on the Mac");
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N4", ServiceXML(@"N4", @"블레싱데이", @[@[@"C-B1", @"블레싱 새 곡"], @[@"C-B2", @"블레싱 둘째"]])) writeToFile:playlistURL.path atomically:YES], @"mac adds it to the server service");
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"mac"] && [n4[@"macOnlyOrder"] boolValue] && [n4[@"macNewDocuments"] isEqual:@[@"블레싱 둘째.pro6"]], [NSString stringWithFormat:@"a document added on the Mac goes up with the order: %@ %@", n4[@"status"], n4[@"macNewDocuments"]]);
        synced = [engine syncRows:@[n4] forced:nil automatic:YES];
        Check([synced[@"created"][@"created"] containsObject:@"블레싱 둘째.pro6"] && [synced[@"upload"][@"created"][@"created"] count] == 0 && [synced[@"upload"][@"uploaded"] containsObject:@"블레싱데이"], [NSString stringWithFormat:@"automatic upload sends the document once: %@", synced]);
        Check([ServerDoc(@"블레싱 둘째.pro6")[@"version"] isEqual:@1], @"version not bumped twice");
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"same"] && !Missing(n4), [NSString stringWithFormat:@"same after the automatic upload: %@", n4[@"status"]]);

        //   e. 비교한 뒤 서버에 같은 이름의 문서가 생겼다: 409 → 정리 창, 덮어쓰지 않는다.
        Check([Doc(@"블레싱 넷째 Mac") writeToFile:Local(@"블레싱 넷째") atomically:YES], @"another new Mac document");
        Check([YBPlaylistReplacing(YBReadPlaylist(playlistURL), @"N5", ServiceXML(@"N5", @"2026 블레싱데이", @[@[@"C-B5", @"블레싱 셋째"], @[@"C-B6", @"블레싱 넷째"]])) writeToFile:playlistURL.path atomically:YES], @"mac adds it to its service");
        rows = Sync(); n5 = RowNamed(rows, @"2026 블레싱데이");
        Check([n5[@"macNewDocuments"] isEqual:@[@"블레싱 넷째.pro6"]], @"new document listed before the collision");
        [web upload:Doc(@"블레싱 넷째 웹") path:@"블레싱 넷째.pro6" previous:nil];
        synced = [engine syncRows:@[n5] forced:nil automatic:NO];
        Check([synced[@"created"][@"collisions"] isEqual:@[@"블레싱 넷째.pro6"]] && [synced[@"created"][@"created"] count] == 0, [NSString stringWithFormat:@"same name on the server is a collision: %@", synced]);
        Check([ServerDoc(@"블레싱 넷째.pro6")[@"version"] isEqual:@1] && [[NSData dataWithContentsOfFile:Local(@"블레싱 넷째")] isEqual:Doc(@"블레싱 넷째 Mac")], @"neither side overwritten");
        Check([[[engine lastFullCheck][@"collisions"] valueForKey:@"path"] containsObject:@"블레싱 넷째.pro6"], @"collision listed for the organizer");

        // 32. 오른쪽 클릭 강제 동작 예약: [적용] 한 번에 강제 동작과 고른 줄을 함께 하고, 강제 동작과 겹치는 줄은 미룬다.
        Check([Doc(@"블레싱 Mac 고침") writeToFile:Local(@"블레싱 새 곡") atomically:YES], @"mac edits a document");
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이"); n5 = RowNamed(rows, @"2026 블레싱데이");
        Check([n4[@"macOnlyDocuments"] isEqual:@[@"블레싱 새 곡.pro6"]], @"mac edit waits for upload");
        NSArray *forced = @[@{@"kind": @"document", @"action": @"mac", @"path": @"블레싱 새 곡.pro6", @"label": @"블레싱 새 곡 · Mac 것 올리기"},
                            @{@"kind": @"order", @"fromServer": @YES, @"row": n5, @"label": @"2026 블레싱데이 · 서버 순서로 덮어쓰기"}];
        synced = [engine syncRows:@[n4, n5] forced:forced automatic:NO];
        Check([synced[@"forced"][@"done"] count] == 2 && [synced[@"forced"][@"failed"] count] == 0 && [synced[@"deferred"] isEqual:@[@"블레싱데이", @"2026 블레싱데이"]], [NSString stringWithFormat:@"forced actions run once, overlapping rows deferred: %@", synced]);
        Check([ServerDoc(@"블레싱 새 곡.pro6")[@"version"] isEqual:@2] && [synced[@"apply"][@"applied"] isEqual:@[@"2026 블레싱데이"]], [NSString stringWithFormat:@"document uploaded once, order applied from the server: %@", synced]);
        rows = Sync();
        Check([RowNamed(rows, @"블레싱데이")[@"status"] isEqual:@"same"], [NSString stringWithFormat:@"one compare after the batch shows the result: %@", RowNamed(rows, @"블레싱데이")[@"status"]]);

        // 33. PP6가 켜져 있을 때: 예배가 받을 문서 중 Mac에 없던 것과 그 그림만 지금 넣는다. 고친 기존 문서·재생목록은 PP6를 닫은 뒤 [적용].
        NSData *freshBytes = Doc(imageXML);
        [web upload:freshBytes path:@"웹 새 악보.pro6" previous:nil];
        NSDictionary *(^PlanOf)(NSString *) = ^NSDictionary *(NSString *node) { return [web request:[NSString stringWithFormat:@"/api/playlists/%@/plan?node=%@", libraryID, node] method:@"GET" body:nil headers:nil]; };
        NSDictionary *n4Plan = PlanOf(@"N4"), *blessDoc = nil;
        for (NSDictionary *d in n4Plan[@"documents"]) if ([d[@"path"] isEqual:@"블레싱 새 곡.pro6"]) blessDoc = d;
        [web upload:Doc(@"블레싱 웹 고침") path:@"블레싱 새 곡.pro6" previous:blessDoc];
        n4Plan = PlanOf(@"N4");
        [web request:[NSString stringWithFormat:@"/api/playlists/%@/nodes?node=N4", libraryID] method:@"PUT" body:[NSJSONSerialization dataWithJSONObject:@{@"xml": ServiceXML(@"N4", @"블레싱데이", @[@[@"C-B1", @"블레싱 새 곡"], @[@"C-B2", @"블레싱 둘째"], @[@"C-B7", @"웹 새 악보"]]), @"baseNodeHash": n4Plan[@"playlist"][@"sha256"]} options:0 error:NULL] headers:@{@"Content-Type": @"application/json", @"X-YebaeOn-Sync": @"2"}];
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check([n4[@"status"] isEqual:@"receive"] && [[n4[@"documents"] valueForKey:@"path"] containsObject:@"웹 새 악보.pro6"] && [[n4[@"documents"] valueForKey:@"path"] containsObject:@"블레싱 새 곡.pro6"], [NSString stringWithFormat:@"service receives a new and a changed document: %@ %@", n4[@"status"], [n4[@"documents"] valueForKey:@"path"]]);
        NSData *playlistWhileRunning = YBReadPlaylist(playlistURL), *blessWhileRunning = [NSData dataWithContentsOfFile:Local(@"블레싱 새 곡")];
        NSString *lastApplyRunning = [engine.receipt value:@"lastApplyID"];
        engine.presenterRunning = ^BOOL { return YES; };
        NSDictionary *placedNow = [engine placeNewFiles:@[n4]];
        Check([placedNow[@"documents"] isEqual:@[@"웹 새 악보.pro6"]] && [placedNow[@"failed"] count] == 0, [NSString stringWithFormat:@"only the document missing on the Mac goes in while PP6 runs: %@", placedNow]);
        Check([[NSData dataWithContentsOfFile:Local(@"웹 새 악보")] isEqual:freshBytes], @"new document written");
        Check([[NSData dataWithContentsOfFile:Local(@"블레싱 새 곡")] isEqual:blessWhileRunning] && [YBReadPlaylist(playlistURL) isEqual:playlistWhileRunning], @"existing document and playlist untouched while PP6 runs");
        if (withImage) Check([placedNow[@"images"] containsObject:imagePath] && [[NSData dataWithContentsOfFile:imagePath] isEqual:[NSData dataWithBytes:png length:sizeof png]], [NSString stringWithFormat:@"its image placed and reported for Finder: %@", placedNow[@"images"]]);
        Check([[engine.receipt value:@"lastApplyID"] ?: @"" isEqual:lastApplyRunning ?: @""] && ![NSFileManager.defaultManager fileExistsAtPath:[profile stringByAppendingPathComponent:@"apply-journal.json"]], @"new files leave no journal and keep the last apply undoable");
        Check([[engine placeNewFiles:@[n4]][@"documents"] count] == 0, @"placing again writes nothing");
        BOOL stillRefused = NO; @try { [engine apply:@[n4]]; } @catch (NSException *e) { stillRefused = [e.reason containsString:@"ProPresenter"]; }
        Check(stillRefused, @"the rest still waits for PP6 to close");
        engine.presenterRunning = ^BOOL { return NO; };
        rows = Sync(); n4 = RowNamed(rows, @"블레싱데이");
        Check(![[n4[@"documents"] valueForKey:@"path"] containsObject:@"웹 새 악보.pro6"] && [[n4[@"documents"] valueForKey:@"path"] containsObject:@"블레싱 새 곡.pro6"], [NSString stringWithFormat:@"placed document is already same, the changed one still waits: %@", [n4[@"documents"] valueForKey:@"path"]]);
        result = [engine apply:@[n4]];
        Check([result[@"failed"] count] == 0 && [[NSData dataWithContentsOfFile:Local(@"블레싱 새 곡")] isEqual:Doc(@"블레싱 웹 고침")], [NSString stringWithFormat:@"after PP6 closes the rest is applied: %@", result]);
        Check([[[YBPlaylistNode(YBReadPlaylist(playlistURL), @"N4")[@"items"] valueForKeyPath:@"attrs.UUID"] copy] containsObject:@"C-B7"], @"service order now includes the new document");
        Check([RowNamed(Sync(), @"블레싱데이")[@"status"] isEqual:@"same"], @"same after both steps");
        if (withImage) [NSFileManager.defaultManager removeItemAtPath:imagePath error:NULL];

        // 34. 일괄 작업 묶음(sync.md 14): 일지의 batch 줄로 알고, 체크하면 서버 것을 놓는다. 다 받으면 적용 보고에 싣고 줄이 사라진다.
        {
            NSDictionary *admin = Admin();
            NSDictionary *fresh = [web upload:Doc(@"묶음 새 곡 1") path:@"묶음 새 곡.pro6" previous:nil];
            NSDictionary *clash = [web upload:Doc(@"묶음 겹침 서버") path:@"묶음 겹침.pro6" previous:nil];
            NSDictionary *equal = [web upload:Doc(@"묶음 같음") path:@"묶음 같음.pro6" previous:nil];
            Check([Doc(@"묶음 겹침 Mac") writeToFile:Local(@"묶음 겹침") atomically:YES] && [Doc(@"묶음 같음") writeToFile:Local(@"묶음 같음") atomically:YES], @"same-name mac files not linked to the server");
            NSMutableArray *batchImages = [NSMutableArray array];
            NSString *missingImage = [mediaDir stringByAppendingPathComponent:[NSString stringWithFormat:@"sync2-batch-%@.png", NSUUID.UUID.UUIDString]];
            NSString *otherImage = [mediaDir stringByAppendingPathComponent:[NSString stringWithFormat:@"sync2-batch-other-%@.png", NSUUID.UUID.UUIDString]];
            unsigned char missingBytes[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 'b', 'a', 't', '1'}, otherBytes[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 'b', 'a', 't', '2'};
            NSData *missingData = [NSData dataWithBytes:missingBytes length:sizeof missingBytes], *otherData = [NSData dataWithBytes:otherBytes length:sizeof otherBytes];
            if (withImage && [missingData writeToFile:missingImage atomically:YES] && [otherData writeToFile:otherImage atomically:YES]) {
                NSString *(^ImageXML)(NSString *) = ^NSString *(NSString *path) { return [NSString stringWithFormat:@"<RVImageElement source=\"file://%@\"/>", [path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]]; };
                Check([[engine uploadMediaForDocuments:@[Doc([ImageXML(missingImage) stringByAppendingString:ImageXML(otherImage)])]][@"registered"] integerValue] == 2, @"batch images registered");
                [batchImages addObject:@{@"path": missingImage, @"sha256": YBHash(missingData)}]; [batchImages addObject:@{@"path": otherImage, @"sha256": YBHash(otherData)}];
                [NSFileManager.defaultManager removeItemAtPath:missingImage error:NULL];
                Check([[NSData dataWithBytes:png length:sizeof png] writeToFile:otherImage atomically:YES], @"a different image already at the same path on the Mac");
            }
            NSDictionary *made = Post(@"/api/sync/batches", @{@"name": @"시험 묶음", @"images": batchImages,
                                                             @"docs": @[@{@"id": fresh[@"id"], @"version": fresh[@"version"]}, @{@"id": clash[@"id"], @"version": clash[@"version"]}, @{@"id": equal[@"id"], @"version": equal[@"version"]}]}, admin);
            NSString *batchID = made[@"batch"][@"id"];
            Check(batchID.length && [made[@"accepted"][@"docs"] isEqual:@3] && [made[@"rejected"] count] == 0, [NSString stringWithFormat:@"batch created: %@", made]);
            rows = Sync(); NSDictionary *batch = RowNamed(rows, @"일괄 작업 · 시험 묶음");
            Check([batch[@"status"] isEqual:@"receive"] && [batch[@"bulk"] boolValue] && [batch[@"key"] isEqual:[@"batch:" stringByAppendingString:batchID]], [NSString stringWithFormat:@"batch row from the change log: %@", batch]);
            Check([[NSSet setWithArray:[batch[@"documents"] valueForKey:@"path"]] isEqual:[NSSet setWithArray:@[@"묶음 새 곡.pro6", @"묶음 겹침.pro6"]]] && [batch[@"overwritten"] isEqual:@[@"묶음 겹침.pro6"]] && [batch[@"macChangedDocuments"] count] == 0, [NSString stringWithFormat:@"new and same-name documents to receive, the same-name one overwritten without asking: %@ %@", [batch[@"documents"] valueForKey:@"path"], batch[@"overwritten"]]);
            Check([batch[@"batch"][@"applied"] isEqual:@1] && [batch[@"batch"][@"skipped"] isEqual:@(batchImages.count ? 1 : 0)] && [batch[@"images"] count] == (batchImages.count ? 1 : 0), [NSString stringWithFormat:@"identical file counted applied, a different existing image skipped: %@", batch[@"batch"]]);
            Check([[engine.receipt document:@"묶음 같음.pro6"][@"version"] isEqual:equal[@"version"]], @"identical mac file linked by the compare");
            Check([NSFileManager.defaultManager fileExistsAtPath:[profile stringByAppendingPathComponent:[NSString stringWithFormat:@"batches/%@.json", batchID]]], @"batch list cached");
            NSMutableArray *messages = [NSMutableArray array]; engine.progress = ^(NSString *message) { [messages addObject:message]; };
            batch = RowNamed(Sync(), @"일괄 작업 · 시험 묶음");
            engine.progress = nil;
            Check([batch[@"documents"] count] == 2, @"second compare uses the cached list (304)");
            Check([[messages componentsJoinedByString:@"\n"] rangeOfString:@"일괄 작업 · 시험 묶음 · 지난 비교와 같음"].location != NSNotFound, [NSString stringWithFormat:@"unchanged batch row reused instead of walking every document again: %@", messages]);
            // 대기 폴더: PP6가 켜져 있는 동안 받아 두기만 하고 Mac 문서 폴더는 그대로. 적용은 받아 둔 파일을 쓰고 지운다.
            NSString *waiting = [profile stringByAppendingPathComponent:@"waiting"];
            engine.presenterRunning = ^BOOL { return YES; };
            NSDictionary *waited = [engine prefetchRows:@[batch] limit:100], *progress = waited[@"rows"][batch[@"key"]];
            NSUInteger expected = 2 + (batchImages.count ? 1 : 0);
            Check([progress[@"total"] isEqual:@(expected)] && [progress[@"ready"] isEqual:@(expected)] && [waited[@"downloaded"] isEqual:@(expected)] && [waited[@"stopped"] isEqual:@""], [NSString stringWithFormat:@"batch prefetched into the waiting folder: %@", waited]);
            Check([[NSData dataWithContentsOfFile:Local(@"묶음 겹침")] isEqual:Doc(@"묶음 겹침 Mac")] && ![NSFileManager.defaultManager fileExistsAtPath:Local(@"묶음 새 곡")], @"prefetch leaves the documents folder alone");
            Check([[engine prefetchRows:@[batch] limit:100][@"downloaded"] isEqual:@0], @"waiting files are not downloaded twice");
            engine.presenterRunning = ^BOOL { return NO; };
            result = [engine apply:@[batch]];
            Check([result[@"failed"] count] == 0 && [result[@"applied"] isEqual:@[@"일괄 작업 · 시험 묶음"]] && [result[@"overwritten"] isEqual:@[@"묶음 겹침.pro6"]], [NSString stringWithFormat:@"batch applied: %@", result]);
            // 다 받은 묶음은 적용과 함께 끝난다: 다음 비교를 기다리지 않고 대기에서 빠지고 결과가 적용 보고에 실린다.
            for (NSDictionary *item in [engine.receipt pending]) Check(![item[@"kind"] isEqual:@"batch"], @"applied batch leaves the waiting list at apply time");
            NSArray *queuedAtApply = [NSJSONSerialization JSONObjectWithData:[[engine.receipt value:@"batchReports"] dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data] options:0 error:NULL];
            Check(queuedAtApply.count == 1 && [queuedAtApply[0][@"id"] isEqual:batchID] && [queuedAtApply[0][@"applied"] isEqual:@(batchImages.count ? 4 : 3)] && [queuedAtApply[0][@"skipped"] isEqual:@(batchImages.count ? 1 : 0)], [NSString stringWithFormat:@"batch result queued at apply time: %@", queuedAtApply]);
            Check([result[@"fromWaiting"] isEqual:@2], [NSString stringWithFormat:@"apply used the waiting files: %@", result[@"fromWaiting"]]);
            NSUInteger waitingLeft = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:[waiting stringByAppendingPathComponent:@"docs"] error:NULL] count] + [[NSFileManager.defaultManager contentsOfDirectoryAtPath:[waiting stringByAppendingPathComponent:@"images"] error:NULL] count];
            Check(waitingLeft == 0, [NSString stringWithFormat:@"used waiting files removed: %lu left", (unsigned long)waitingLeft]);
            Check([[NSData dataWithContentsOfFile:Local(@"묶음 새 곡")] isEqual:Doc(@"묶음 새 곡 1")] && [[NSData dataWithContentsOfFile:Local(@"묶음 겹침")] isEqual:Doc(@"묶음 겹침 서버")], @"server documents placed");
            Check([[NSData dataWithContentsOfFile:[result[@"backup"] stringByAppendingPathComponent:@"documents/묶음 겹침.pro6"]] isEqual:Doc(@"묶음 겹침 Mac")], @"overwritten mac file kept in the backup folder");
            if (batchImages.count) {
                Check([[NSData dataWithContentsOfFile:missingImage] isEqual:missingData] && [result[@"images"] isEqual:@1], @"missing batch image received");
                Check([[NSData dataWithContentsOfFile:otherImage] isEqual:[NSData dataWithBytes:png length:sizeof png]], @"a different existing image is not overwritten");
            }
            rows = Sync();
            Check(RowNamed(rows, @"일괄 작업 · 시험 묶음") == nil && ![NSFileManager.defaultManager fileExistsAtPath:waiting], @"batch row and waiting folder gone once everything is received");
            for (NSDictionary *item in [engine.receipt pending]) Check(![item[@"kind"] isEqual:@"batch"], @"finished batch leaves the waiting list");
            NSArray *queued = [NSJSONSerialization JSONObjectWithData:[[engine.receipt value:@"batchReports"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            Check(queued.count == 1 && [queued[0][@"id"] isEqual:batchID] && [queued[0][@"applied"] isEqual:@(batchImages.count ? 4 : 3)] && [queued[0][@"skipped"] isEqual:@(batchImages.count ? 1 : 0)], [NSString stringWithFormat:@"result queued for the applied report: %@", queued]);
            [engine reportApplied:[engine checkChanges][@"head"] rows:rows];
            Check(![engine.receipt value:@"batchReports"].length, @"queued batch report sent and cleared");
            NSDictionary *listed = nil; for (NSDictionary *b in [web request:@"/api/sync/batches" method:@"GET" body:nil headers:admin][@"batches"]) if ([b[@"id"] isEqual:batchID]) listed = b;
            Check([listed[@"macs"][0][@"state"] isEqual:batchImages.count ? @"partial" : @"applied"] && [listed[@"macs"][0][@"applied"] isEqual:@(batchImages.count ? 4 : 3)], [NSString stringWithFormat:@"Studio sees the mac result: %@", listed]);
            // 덧붙이기: 받은 뒤 Mac에서 고친 문서도 묻지 않고 서버 것. Mac 것은 백업 폴더에만 남고 서버 보관본은 올리지 않는다.
            Check([Doc(@"묶음 새 곡 Mac 고침") writeToFile:Local(@"묶음 새 곡") atomically:YES], @"mac edits a received batch document");
            NSDictionary *freshV2 = [web upload:Doc(@"묶음 새 곡 2") path:@"묶음 새 곡.pro6" previous:fresh];
            NSMutableDictionary *appendHeaders = [admin mutableCopy]; appendHeaders[@"If-Match"] = @"\"1\"";
            NSDictionary *appended = Post([NSString stringWithFormat:@"/api/sync/batches/%@/append", batchID], @{@"docs": @[@{@"id": freshV2[@"id"], @"version": freshV2[@"version"]}]}, appendHeaders);
            Check([appended[@"batch"][@"version"] isEqual:@2], [NSString stringWithFormat:@"batch appended: %@", appended]);
            batch = RowNamed(Sync(), @"일괄 작업 · 시험 묶음");
            Check([[batch[@"documents"] valueForKey:@"path"] isEqual:@[@"묶음 새 곡.pro6"]] && [batch[@"macChangedDocuments"] count] == 0 && [batch[@"overwritten"] isEqual:@[@"묶음 새 곡.pro6"]], [NSString stringWithFormat:@"appended version received again, mac edit overwritten: %@", batch]);
            result = [engine apply:@[batch]];
            Check([result[@"revisions"] isEqual:@0] && [result[@"overwritten"] isEqual:@[@"묶음 새 곡.pro6"]] && [[NSData dataWithContentsOfFile:Local(@"묶음 새 곡")] isEqual:Doc(@"묶음 새 곡 2")], [NSString stringWithFormat:@"server version placed without a server revision: %@", result]);
            Check([[NSData dataWithContentsOfFile:[result[@"backup"] stringByAppendingPathComponent:@"documents/묶음 새 곡.pro6"]] isEqual:Doc(@"묶음 새 곡 Mac 고침")], @"mac edit kept in the backup folder");
            Check(RowNamed(Sync(), @"일괄 작업 · 시험 묶음") == nil, @"appended batch finished");
            // overwriteCollisions 거짓: 같은 이름 Mac 파일은 건드리지 않고 건너뜀으로 센다.
            NSDictionary *kept = [web upload:Doc(@"묶음 안 덮음 서버") path:@"묶음 안 덮음.pro6" previous:nil];
            Check([Doc(@"묶음 안 덮음 Mac") writeToFile:Local(@"묶음 안 덮음") atomically:YES], @"same-name mac file");
            NSString *keepID = Post(@"/api/sync/batches", @{@"name": @"안 덮는 묶음", @"overwriteCollisions": @NO, @"docs": @[@{@"id": kept[@"id"], @"version": kept[@"version"]}]}, admin)[@"batch"][@"id"];
            rows = Sync();
            Check(RowNamed(rows, @"일괄 작업 · 안 덮는 묶음") == nil && [[NSData dataWithContentsOfFile:Local(@"묶음 안 덮음")] isEqual:Doc(@"묶음 안 덮음 Mac")], @"collision skipped when the batch says so");
            queued = [NSJSONSerialization JSONObjectWithData:[[engine.receipt value:@"batchReports"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NSDictionary *keptReport = nil; for (NSDictionary *r in queued) if ([r[@"id"] isEqual:keepID]) keptReport = r;
            Check([keptReport[@"skipped"] isEqual:@1] && [keptReport[@"applied"] isEqual:@0], [NSString stringWithFormat:@"skipped collision reported: %@", queued]);
            [engine reportApplied:[engine checkChanges][@"head"] rows:rows];
            if (batchImages.count) { [NSFileManager.defaultManager removeItemAtPath:missingImage error:NULL]; [NSFileManager.defaultManager removeItemAtPath:otherImage error:NULL]; }
        }

        // 7. PP6가 켜져 있으면 적용하지 않는다.
        engine.presenterRunning = ^BOOL { return YES; };
        BOOL refused = NO; @try { [engine apply:@[n1]]; } @catch (NSException *e) { refused = [e.reason containsString:@"ProPresenter"]; }
        Check(refused, @"apply refused while PP6 runs");

        printf("Sync 2 engine checks passed: %d\n", checks);
        [engine.receipt close];
        [NSFileManager.defaultManager removeItemAtPath:area error:NULL];
        return 0;
    } @catch (NSException *e) {
        fprintf(stderr, "SYNC2 FAIL after %d checks: %s\n", checks, e.reason.UTF8String);
        return 1;
    }
} }
