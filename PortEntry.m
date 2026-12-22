#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

#import "antforest/AntForestManager.h"
#import "antforest/StepSimulator.h"

static void (*originalViewDidLoad)(id, SEL);
static void (*originalViewDidAppear)(id, SEL, BOOL);
static id (*originalTransformResponseData)(id, SEL, id);
static void (*originalUpdateBridgeReadyStatus)(id, SEL, id);
static NSTimeInterval lastWaterGiftTapAt;
static const void *GiftFullProbeKey = &GiftFullProbeKey;

static id findWebViewInController(id controller);
static BOOL hookMethod(Class cls, SEL selector, IMP replacement, IMP *original);
static void tryAutoCollectWaterGift(void);
static void reportWaterGiftTapResult(void);

static void portInstallMarker(id self, SEL _cmd) {}
static NSInteger const AntForestButtonTag = 941204;
static NSString * const AntForestButtonXKey = @"AntForestButtonX";
static NSString * const AntForestButtonYKey = @"AntForestButtonY";
static NSString * const AntForestButtonSideKey = @"AntForestButtonSide";
static const void *AntForestButtonCollapsedKey = &AntForestButtonCollapsedKey;
static const void *AntForestButtonCollapseTokenKey = &AntForestButtonCollapseTokenKey;
static const void *ForestHomeStartKey = &ForestHomeStartKey;
static const void *ForestHomeBridgeKey = &ForestHomeBridgeKey;
static BOOL shouldRevealLeafOnNextForestAppearance = YES;

static BOOL isEnergyRain(NSURL *url, id controller) {
    if (!url && controller) {
        if ([controller respondsToSelector:@selector(url)]) {
            id u = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(url));
            if ([u isKindOfClass:NSURL.class]) url = u;
            else if ([u isKindOfClass:NSString.class]) url = [NSURL URLWithString:u];
        }
        if (!url && [controller respondsToSelector:@selector(currentUrl)]) {
            id u = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(currentUrl));
            if ([u isKindOfClass:NSURL.class]) url = u;
            else if ([u isKindOfClass:NSString.class]) url = [NSURL URLWithString:u];
        }
    }
    if (controller) {
        for (NSString *sel in @[@"appId", @"appID", @"currentAppId", @"appName", @"name", @"title", @"defaultTitle"]) {
            SEL s = NSSelectorFromString(sel);
            if ([controller respondsToSelector:s]) {
                id val = ((id (*)(id, SEL))objc_msgSend)(controller, s);
                NSString *str = [val isKindOfClass:NSString.class] ? val : [val description];
                if ([str containsString:@"68687791"] || [str containsString:@"68687130"] || [str containsString:@"2060090000368899"] || [str containsString:@"能量雨"]) {
                    return YES;
                }
            }
        }
    }
    if (url) {
        NSString *text = [url.absoluteString lowercaseString];
        if ([text containsString:@"energyrain"] || [text containsString:@"energy-rain"] || [text containsString:@"energy_rain"] ||
            [text containsString:@"68687791"] || [text containsString:@"68687130"] || [text containsString:@"2060090000368899"] ||
            [text containsString:@"/p/c/18031y38qhq8"] || [text containsString:@"rain.html"] || [text containsString:@"energyrainhome"]) {
            return YES;
        }
    }
    return NO;
}

static BOOL isEnergyRainURL(NSURL *url) {
    return isEnergyRain(url, nil);
}

static BOOL isForestHomeURL(NSURL *url) {
    if (!url) return NO;
    if (isEnergyRainURL(url)) return NO;
    NSString *str = [url.absoluteString lowercaseString] ?: @"";
    if ([str containsString:@"exchange.html"] || [str containsString:@"listrank.html"] || [str containsString:@"cert.html"]) return NO;
    if ([str containsString:@"pk"] || [str containsString:@"challenge"] || [str containsString:@"pvp"] || [str containsString:@"arena"] || [str containsString:@"rank"]) return NO;
    return ([str containsString:@"180020010001247580"] && [str containsString:@"home.html"]) || ([str containsString:@"60000002"] && [str containsString:@"home.html"]);
}

static BOOL isSelfForestHomeURL(NSURL *url) {
    if (!isForestHomeURL(url)) return NO;
    NSString *urlString = url.absoluteString ?: @"";
    if ([urlString containsString:@"userId="]) {
        NSString *myUid = [[AntForestManager sharedInstance] myUserId];
        if (myUid.length && [urlString containsString:[NSString stringWithFormat:@"userId=%@", myUid]]) {
            return YES;
        }
        return NO; // 包含非本人 userId 说明是好友森林页面
    }
    return YES; // 无 userId 参数即本人森林首页
}

static BOOL isEarnEnergyURL(NSURL *url) {
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"forcewhackmole=y"] || [text containsString:@"whackmole"] || [text containsString:@"earnenergy"] || [text containsString:@"earn_energy"] || [text containsString:@"earn.html"];
}

static BOOL isPkOrChallengeURL(NSURL *url) {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"pvphome"] ||
           [text containsString:@"pvprecord"] ||
           [text containsString:@"pkcontest"] ||
           [text containsString:@"pkfind"] ||
           [text containsString:@"pkrank"] ||
           [text containsString:@"challenge"] ||
           [text containsString:@"arena"];
}

static BOOL isLotteryURL(NSURL *url) {
    if (!url) return NO;
    if (isEnergyRainURL(url)) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    if ([text containsString:@"welfarerank.html"]) return NO;
    return [text containsString:@"lotterymachine"] ||
           [text containsString:@"antforestdraw"] ||
           ([text containsString:@"180020010001279274"] && ![text containsString:@"energyrain"]);
}

static BOOL isRewardTaskURL(NSURL *url) {
    if (!url) return NO;
    if (isEnergyRainURL(url)) return NO;
    if (isForestHomeURL(url)) return NO;
    if (isLotteryURL(url)) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"lottery"] ||
           [text containsString:@"draw"] ||
           [text containsString:@"vitality"] ||
           [text containsString:@"exchange.html"];
}

static BOOL isOceanURL(NSURL *url) {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"2021003115672468"] || [text containsString:@"antocean"];
}

static BOOL isAIFishURL(NSURL *url) {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"180020010001290531"] || [text containsString:@"aifish"] || [text containsString:@"antaifish"];
}

static BOOL isDodoURL(NSURL *url) {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"180020380000000108"] || [text containsString:@"antdodo"] || [text containsString:@"68687886"];
}

static BOOL isFarmURL(NSURL *url) {
    if (!url) return NO;
    if ([AntForestManager isManorURL:url]) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    if ([text containsString:@"66666674"] || [text containsString:@"2017090512380701"] || [text containsString:@"antfarm"] || [text containsString:@"ant_farm"]) return NO;
    return [text containsString:@"alipayfarm"] ||
           [text containsString:@"tmfarm"] ||
           [text containsString:@"babafarm"] ||
           [text containsString:@"orchard"] ||
           [text containsString:@"180020010001263018"] ||
           [text containsString:@"68687599"];
}

static BOOL isGoldenBeanURL(NSURL *url) {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    return [text containsString:@"180020010001291350"] ||
           [text containsString:@"goldenbean"];
}

static id rewardBridgeFromController(id controller) {
    if (!controller) return nil;
    NSMutableArray *objects = [NSMutableArray arrayWithObject:controller];
    for (NSString *name in @[ @"contentView", @"rvkContentView" ]) {
        SEL selector = NSSelectorFromString(name);
        if ([controller respondsToSelector:selector]) {
            id contentView = ((id (*)(id, SEL))objc_msgSend)(controller, selector);
            if (contentView) [objects addObject:contentView];
        }
    }
    for (id object in objects) {
        for (NSString *name in @[ @"jsBridge", @"bridge" ]) {
            SEL selector = NSSelectorFromString(name);
            if (![object respondsToSelector:selector]) continue;
            id bridge = ((id (*)(id, SEL))objc_msgSend)(object, selector);
            if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) return bridge;
        }
    }
    return nil;
}

static BOOL isForestBridgeAlive(id bridge) {
    if (!bridge) return NO;
    @try {
        if ([bridge respondsToSelector:@selector(contentView)]) {
            id cv = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(contentView));
            if (!cv) return NO;
            if ([cv respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                if (!wv) return NO;
            }
        }
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static id forestBridgeFromController(id controller) {
    if (!controller) return nil;
    NSMutableArray *objects = [NSMutableArray arrayWithObject:controller];
    for (NSString *name in @[ @"contentView", @"rvkContentView" ]) {
        SEL selector = NSSelectorFromString(name);
        if ([controller respondsToSelector:selector]) {
            id contentView = ((id (*)(id, SEL))objc_msgSend)(controller, selector);
            if (contentView) [objects addObject:contentView];
        }
    }
    for (id object in objects) {
        for (NSString *name in @[@"jsBridge", @"bridge"]) {
            SEL selector = NSSelectorFromString(name);
            if (![object respondsToSelector:selector]) continue;
            id bridge = ((id (*)(id, SEL))objc_msgSend)(object, selector);
            if ([bridge isKindOfClass:NSClassFromString(@"PSDJsBridge")]) {
                if (isForestBridgeAlive(bridge)) return bridge;
            }
        }
    }
    return nil;
}

static __weak id currentForestHomeController = nil;

static id forestControllerForBridge(id bridge) {
    id contentView = [bridge respondsToSelector:@selector(contentView)] ? ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(contentView)) : nil;
    for (NSString *name in @[ @"rvkViewController", @"psdViewController" ]) {
        SEL selector = NSSelectorFromString(name);
        if ([contentView respondsToSelector:selector]) return ((id (*)(id, SEL))objc_msgSend)(contentView, selector);
    }
    return nil;
}

static id findAnyForestController(void) {
    if (currentForestHomeController) {
        NSURL *curUrl = [currentForestHomeController respondsToSelector:@selector(url)] ? ((NSURL *(*)(id, SEL))objc_msgSend)(currentForestHomeController, @selector(url)) : nil;
        if (!curUrl || isSelfForestHomeURL(curUrl)) {
            return currentForestHomeController;
        }
    }
    AntForestManager *manager = AntForestManager.sharedInstance;
    if (manager.jsBridge && isForestBridgeAlive(manager.jsBridge)) {
        id c = forestControllerForBridge(manager.jsBridge);
        if (c) {
            NSURL *u = [c respondsToSelector:@selector(url)] ? ((NSURL *(*)(id, SEL))objc_msgSend)(c, @selector(url)) : nil;
            if (!u || isSelfForestHomeURL(u)) return c;
        }
    }
    NSArray *windows = nil;
    if ([UIApplication.sharedApplication respondsToSelector:@selector(windows)]) {
        windows = [UIApplication.sharedApplication windows];
    }
    for (UIWindow *w in windows) {
        UIViewController *root = w.rootViewController;
        if (!root) continue;
        NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
        while (queue.count) {
            UIViewController *vc = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if (!vc) continue;
            NSURL *url = [vc respondsToSelector:@selector(url)] ? ((NSURL *(*)(id, SEL))objc_msgSend)(vc, @selector(url)) : nil;
            if (url && isSelfForestHomeURL(url)) return vc;
            if (vc.presentedViewController) [queue addObject:vc.presentedViewController];
            if ([vc isKindOfClass:[UINavigationController class]]) {
                [queue addObjectsFromArray:[(UINavigationController *)vc viewControllers]];
            }
            if ([vc isKindOfClass:[UITabBarController class]]) {
                [queue addObjectsFromArray:[(UITabBarController *)vc viewControllers]];
            }
            [queue addObjectsFromArray:vc.childViewControllers];
        }
    }
    return nil;
}

static void startSilentRewardContext(id forestController);

static void probeAndRestoreForestBridge(void) {
    static BOOL sIsProbingForestBridge = NO;
    if (sIsProbingForestBridge) return;
    sIsProbingForestBridge = YES;
    @try {
        AntForestManager *manager = AntForestManager.sharedInstance;
        // 检查当前绑定的森林首页 bridge 是否仍然存活（真后台下 WebProcess 崩溃或释放后自动重构）
        if (manager.jsBridge && !isForestBridgeAlive(manager.jsBridge)) {
            manager.jsBridge = nil;
            [manager recordStage:@"诊断 · 检测到森林首页 Bridge 已失效/脱落，正在自动重新探针绑定"];
        }
        id controller = findAnyForestController();
        if (controller) {
            id bridge = forestBridgeFromController(controller) ?: rewardBridgeFromController(controller);
            if (bridge && !manager.jsBridge) {
                manager.jsBridge = bridge;
                [manager recordStage:@"诊断 · 后台探针绑定森林首页 H5 Bridge"];
            }
            if (manager.rewardTaskBridge && manager.rewardTaskBridge != manager.jsBridge) {
                NSString *rtUrlStr = [manager effectiveUrlForBridge:manager.rewardTaskBridge];
                NSURL *rtUrl = rtUrlStr.length ? [NSURL URLWithString:rtUrlStr] : nil;
                if (!isForestBridgeAlive(manager.rewardTaskBridge) || (rtUrl && isPkOrChallengeURL(rtUrl))) {
                    manager.rewardTaskBridge = manager.jsBridge;
                }
            }
            if (!manager.rewardTaskBridge && manager.jsBridge) {
                manager.rewardTaskBridge = manager.jsBridge;
            }
            if (!manager.rewardTaskBridge) {
                startSilentRewardContext(controller);
            }
        }
    } @finally {
        sIsProbingForestBridge = NO;
    }
}

static void startSilentRewardContext(id forestController) {
    AntForestManager *manager = AntForestManager.sharedInstance;
    if (!manager.enableAutoRewardTasks) return;
    if (manager.rewardTaskBridge) return;
    id session = nil;
    for (NSString *name in @[ @"rvkSession", @"session" ]) {
        SEL selector = NSSelectorFromString(name);
        if ([forestController respondsToSelector:selector]) {
            session = ((id (*)(id, SEL))objc_msgSend)(forestController, selector);
            if (session) break;
        }
    }
    SEL daemonSelector = NSSelectorFromString(@"daemonView");
    id daemonView = [session respondsToSelector:daemonSelector] ? ((id (*)(id, SEL))objc_msgSend)(session, daemonSelector) : nil;
    id bridge = rewardBridgeFromController(daemonView) ?: forestBridgeFromController(forestController) ?: manager.jsBridge;
    BOOL ready = bridge && (![bridge respondsToSelector:@selector(isBridgeReady)] || ((BOOL (*)(id, SEL))objc_msgSend)(bridge, @selector(isBridgeReady)));
    NSLog(@"[AntForestPort][RewardSessionProbe] controller=%@ session=%@ daemon=%@ bridge=%@ ready=%d", forestController ? NSStringFromClass([forestController class]) : @"nil", session ? NSStringFromClass([session class]) : @"nil", daemonView ? NSStringFromClass([daemonView class]) : @"nil", bridge ? NSStringFromClass([bridge class]) : @"nil", ready);
    [manager recordStage:[NSString stringWithFormat:@"诊断 · 首页后台：会话探针 session=%@ daemon=%@ bridge=%d ready=%d", session ? NSStringFromClass([session class]) : @"无", daemonView ? NSStringFromClass([daemonView class]) : @"无", bridge != nil, ready]];
    if (bridge) {
        manager.rewardTaskBridge = bridge;
        [manager recordStage:@"诊断 · 首页后台：后台会话奖励桥接已就绪"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [manager queryVitalityTaskList];
        });
    }
}

static void finishForestHomeStart(id controller, id bridge) {
    if (!controller || !bridge || !objc_getAssociatedObject(controller, ForestHomeStartKey)) return;
    AntForestManager *manager = AntForestManager.sharedInstance;
    manager.jsBridge = bridge;
    objc_setAssociatedObject(controller, ForestHomeStartKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static NSTimeInterval sLastHomeBridgeLogTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastHomeBridgeLogTime > 30.0) {
        sLastHomeBridgeLogTime = now;
        [manager recordStage:@"收取 · 森林首页 H5 Bridge 已就绪"];
    }
    startSilentRewardContext(controller);
    if (manager.enableWaterOnLaunch) [manager startLaunchWateringThenCollect];
    else if ([manager hasAnyAutomationEnabled]) {
        if (manager.isScanRunning) {
            [manager recordStage:@"诊断 · 首页桥接就绪：前一轮扫描执行中，跳过重复启动"];
            return;
        }
        [manager recordStage:@"诊断 · 首页桥接就绪，平滑延迟启动自动巡检"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            if ([manager hasAnyAutomationEnabled] && !manager.isScanRunning && manager.jsBridge) {
                [manager autoCollectBubbles];
            }
        });
    }
}

static void startForestHomeWhenBridgeReady(id controller) {
    if (objc_getAssociatedObject(controller, ForestHomeStartKey)) return;
    objc_setAssociatedObject(controller, ForestHomeStartKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __unsafe_unretained id weakController = controller;
    __block NSUInteger attempts = 0;
    __block void (^waitForBridge)(void);
    waitForBridge = ^{
        id currentController = weakController;
        NSURL *url = [currentController respondsToSelector:@selector(url)] ? [currentController url] : nil;
        if (!currentController || !isForestHomeURL(url) || isEarnEnergyURL(url)) { waitForBridge = nil; return; }
        id bridge = forestBridgeFromController(currentController) ?: objc_getAssociatedObject(currentController, ForestHomeBridgeKey);
        if (bridge) {
            finishForestHomeStart(currentController, bridge);
            waitForBridge = nil;
            return;
        }
        if (++attempts >= 10) {
            objc_setAssociatedObject(currentController, ForestHomeStartKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [AntForestManager.sharedInstance recordStage:@"收取 · 森林首页 H5 Bridge 等待超时"];
            waitForBridge = nil;
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), waitForBridge);
    };
    waitForBridge();
}

static inline BOOL isStrictPkOperationName(NSString *opType) {
    if (!opType.length) return NO;
    NSString *lower = [opType lowercaseString];
    if ([lower containsString:@"energychallenge"] ||
        [lower containsString:@"challengerank"] ||
        [lower containsString:@"pvphome"] ||
        [lower containsString:@"energypvp"] ||
        [lower containsString:@"matchpvp"] ||
        [lower containsString:@"filluserrobflag"]) {
        return YES;
    }
    if ([lower hasSuffix:@".pk"] || [lower containsString:@".pk."] || [lower containsString:@"pkhome"]) {
        return YES;
    }
    return NO;
}

static BOOL isPkOrPvpOrLeaderboardResponse(id value) {
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dict = (NSDictionary *)value;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : dict;
    
    // 领奖励/活力/海洋任务等普通任务列表绝对不是 PK 榜
    if (resData[@"taskInfoList"] || dict[@"taskInfoList"] || resData[@"taskList"] || dict[@"taskList"] ||
        resData[@"antOceanTaskVOList"] || dict[@"antOceanTaskVOList"] || resData[@"signModel"] || dict[@"signModel"]) {
        return NO;
    }
    
    NSString *opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: @"")];
    if (isStrictPkOperationName(opType)) {
        return YES;
    }
    
    if (resData[@"combineHandlerVOMap"][@"energyPvpInfo"] || dict[@"combineHandlerVOMap"][@"energyPvpInfo"]) return YES;
    if (resData[@"combineHandlerVOMap"][@"energyChallengeRank"] || dict[@"combineHandlerVOMap"][@"energyChallengeRank"]) return YES;
    if (resData[@"energyPvpInfo"] || dict[@"energyPvpInfo"]) return YES;
    if (resData[@"energyChallengeRank"] || dict[@"energyChallengeRank"]) return YES;
    if (resData[@"rankDisplayParamsVO"] || dict[@"rankDisplayParamsVO"]) return YES;
    if (resData[@"dynamicPromoteVO"] || dict[@"dynamicPromoteVO"]) return YES;
    if (resData[@"promoteLineEnergy"] || dict[@"promoteLineEnergy"]) return YES;
    if (resData[@"nextRankLevelName"] || dict[@"nextRankLevelName"]) return YES;
    if (resData[@"promoteCount"] || dict[@"promoteCount"]) return YES;
    if (resData[@"extendInfo"][@"rankHeadPortraitVOS"] || dict[@"extendInfo"][@"rankHeadPortraitVOS"]) return YES;
    if (resData[@"rankHeadPortraitVOS"] || dict[@"rankHeadPortraitVOS"]) return YES;
    if (resData[@"userPkInfo"] || dict[@"userPkInfo"]) return YES;
    if (resData[@"pkRanking"] || dict[@"pkRanking"]) return YES;
    if (resData[@"pkRankList"] || dict[@"pkRankList"]) return YES;
    if (resData[@"pkDatas"] || dict[@"pkDatas"]) return YES;
    if (resData[@"currentSeasonInfo"] || dict[@"currentSeasonInfo"]) return YES;
    if (resData[@"seasonInfo"] || dict[@"seasonInfo"]) return YES;
    if (resData[@"challengeRank"] || dict[@"challengeRank"]) return YES;
    if (resData[@"pkTaskList"] || dict[@"pkTaskList"]) return YES;
    if (resData[@"pkTasks"] || dict[@"pkTasks"]) return YES;
    if (resData[@"friendRanking"] || dict[@"friendRanking"]) return YES;
    if (resData[@"totalDatas"] || dict[@"totalDatas"]) return YES;
    if (resData[@"totalData"] || dict[@"totalData"]) return YES;
    if (resData[@"myself"] && [resData[@"myself"][@"rank"] integerValue] > 0 && !resData[@"bubbles"] && !resData[@"wateringBubbles"] && !resData[@"userBaseInfo"]) return YES;
    
    return NO;
}

static BOOL isForestResponse(id value) {
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *response = value;
    NSDictionary *data = [response[@"resData"] isKindOfClass:NSDictionary.class] ? response[@"resData"] : nil;
    BOOL hasBubbles = (response[@"bubbles"] || response[@"wateringBubbles"] || data[@"bubbles"] || data[@"wateringBubbles"]);
    BOOL hasUser = (response[@"userBaseInfo"] || response[@"loginUserBaseInfo"] || response[@"userEnergy"] || data[@"userBaseInfo"] || data[@"loginUserBaseInfo"] || data[@"userEnergy"] || data[@"combineHandlerVOMap"]);
    BOOL isPkOrSeason = isPkOrPvpOrLeaderboardResponse(value);
    return (hasBubbles && hasUser) || data[@"totalDatas"] || data[@"friendRanking"] || data[@"myself"] || data[@"friendId"] || data[@"combineHandlerVOMap"] || isPkOrSeason;
}

static BOOL isMyHomeResponse(id value, AntForestManager *manager) {
    NSDictionary *response = [value isKindOfClass:NSDictionary.class] ? value : nil;
    if (!response) return NO;
    NSDictionary *resData = [response[@"resData"] isKindOfClass:NSDictionary.class] ? response[@"resData"] : response;
    
    // 1. 严禁将 PK 榜、排行榜、赛季、擂台等回包误判为本人森林首页
    if (isPkOrPvpOrLeaderboardResponse(value)) return NO;
    
    // 2. 好友森林页面绝对不是本人森林首页
    if ([resData[@"nextAction"] isEqualToString:@"Friend"] || [response[@"nextAction"] isEqualToString:@"Friend"]) return NO;
    
    // 3. 必须具备森林首页专属特征（如 userEnergy、或挂在主树上的气泡）
    BOOL hasHomeFeatures = (resData[@"userEnergy"] != nil || response[@"userEnergy"] != nil ||
                            resData[@"bubbles"] != nil || response[@"bubbles"] != nil ||
                            resData[@"wateringBubbles"] != nil || response[@"wateringBubbles"] != nil);
    if (!hasHomeFeatures) return NO;
    
    // 4. 严格校验本人 UID
    NSDictionary *base = [response[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? response[@"userBaseInfo"] :
                         ([resData[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"userBaseInfo"] :
                         ([response[@"loginUserBaseInfo"] isKindOfClass:NSDictionary.class] ? response[@"loginUserBaseInfo"] :
                         ([resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] : nil)));
    return manager.myUserId.length && [base[@"userId"] isEqualToString:manager.myUserId];
}

static void tryAutoCollectWaterGift(void) {
    // 彻底停用 Canvas 盲点坐标触摸，杜绝误触巡护动物跳转保护地小程序(68687842)或误触庄园
    // 巡护动物能量已 100% 由 matchFriendIdAndBubbles 提取 propId/animalId 走原生 RPC 安全精准收割
    [[AntForestManager sharedInstance] receiveAnimalPartnerEnergy];
}

static id findWebViewRecursively(UIView *view, SEL evaluate) {
    if (!view) return nil;
    if ([view respondsToSelector:evaluate]) return view;
    for (UIView *sub in view.subviews) {
        id found = findWebViewRecursively(sub, evaluate);
        if (found) return found;
    }
    return nil;
}

static id findWebViewInController(id controller) {
    if (!controller) return nil;
    SEL evaluate = @selector(evaluateJavaScript:completionHandler:);
    for (NSString *selName in @[@"webView", @"psdContentView", @"h5WebView", @"contentView", @"rvkContentView"]) {
        SEL s = NSSelectorFromString(selName);
        if ([controller respondsToSelector:s]) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(controller, s);
            if (obj && [obj respondsToSelector:evaluate]) return obj;
            if ([obj isKindOfClass:UIView.class]) {
                id found = findWebViewRecursively((UIView *)obj, evaluate);
                if (found) return found;
            }
        }
    }
    if ([controller respondsToSelector:@selector(view)]) {
        UIView *v = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(view));
        if ([v isKindOfClass:UIView.class]) {
            id found = findWebViewRecursively(v, evaluate);
            if (found) return found;
        }
    }
    return nil;
}

static NSURL *urlFromController(id controller) {
    if (!controller) return nil;
    if ([controller respondsToSelector:@selector(curUrl)]) {
        id u = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(curUrl));
        if ([u isKindOfClass:NSURL.class]) return u;
        if ([u isKindOfClass:NSString.class]) return [NSURL URLWithString:u];
    }
    if ([controller respondsToSelector:@selector(url)]) {
        id u = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(url));
        if ([u isKindOfClass:NSURL.class]) return u;
        if ([u isKindOfClass:NSString.class]) return [NSURL URLWithString:u];
    }
    if ([controller respondsToSelector:@selector(currentUrl)]) {
        id u = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(currentUrl));
        if ([u isKindOfClass:NSURL.class]) return u;
        if ([u isKindOfClass:NSString.class]) return [NSURL URLWithString:u];
    }
    id webView = findWebViewInController(controller);
    if (webView && [webView respondsToSelector:@selector(URL)]) {
        id u = ((id (*)(id, SEL))objc_msgSend)(webView, @selector(URL));
        if ([u isKindOfClass:NSURL.class]) return u;
    }
    return nil;
}

static void installEnergyRainCollector(id controller) {
    id webView = [controller respondsToSelector:@selector(webView)] ? ((id (*)(id, SEL))objc_msgSend)(controller, @selector(webView)) : nil;
    if (!webView) webView = findWebViewInController(controller);
    SEL evaluate = @selector(evaluateJavaScript:completionHandler:);
    if (![webView respondsToSelector:evaluate]) {
        NSLog(@"[AntForestRain] collector unavailable");
        return;
    }
    
    NSString *script = @"(()=>{"
        "if(window.__antForestRainCollectorHook===6)return 'already installed';"
        "window.__antForestRainCollectorHook=6;"
        "const state={frames:{}};"
        "const parseStride=(f,stride)=>{"
            "const v=stride/4,a=[];"
            "for(let i=0;i+stride-1<f.length;i+=stride){"
                "const xs=[f[i],f[i+v],f[i+v*2],f[i+v*3]],ys=[f[i+1],f[i+v+1],f[i+v*2+1],f[i+v*3+1]];"
                "if(xs.every(Number.isFinite)&&ys.every(Number.isFinite)){"
                    "const x=Math.min(...xs),y=Math.min(...ys),w=Math.max(...xs)-x,h=Math.max(...ys)-y;"
                    "if(w>5&&h>5)a.push({x,y,w,h});"
                "}"
            "}"
            "return a;"
        "};"
        "const detectAndParse=(d)=>{"
            "try{"
                "const b=d instanceof ArrayBuffer?d:d.buffer;"
                "if(!b)return{stride:0,boxes:[]};"
                "const o=d.byteOffset||0;if(o%4!==0)return{stride:0,boxes:[]};"
                "const len=Math.floor(d.byteLength/4);if(len<20)return{stride:0,boxes:[]};"
                "const f=new Float32Array(b,o,len);"
                "const can24=(d.byteLength%96===0),can20=(d.byteLength%80===0);"
                "if(can24&&can20){"
                    "const looks20=(Number.isFinite(f[5])&&f[5]>100&&Number.isFinite(f[6])&&Math.abs(f[6])<1);"
                    "const looks24=(Number.isFinite(f[6])&&f[6]>100&&Number.isFinite(f[7])&&Math.abs(f[7])<1);"
                    "if(looks20&&!looks24){const a=parseStride(f,20);if(a.length)return{stride:20,boxes:a};}"
                    "if(looks24&&!looks20){const a=parseStride(f,24);if(a.length)return{stride:24,boxes:a};}"
                "}"
                "if(can20&&!can24){const a=parseStride(f,20);if(a.length)return{stride:20,boxes:a};}"
                "if(can24){const a=parseStride(f,24);if(a.length)return{stride:24,boxes:a};}"
                "if(can20){const a=parseStride(f,20);if(a.length)return{stride:20,boxes:a};}"
                "return{stride:0,boxes:[]};"
            "}catch(_){return{stride:0,boxes:[]};}"
        "};"
        "const dispatchTouch=(el,type,t,active)=>{"
            "try{"
                "let e;"
                "try{"
                    "const touch=new Touch(t);"
                    "e=new TouchEvent(type,{bubbles:true,cancelable:true,touches:active?[touch]:[],targetTouches:active?[touch]:[],changedTouches:[touch]});"
                "}catch(_){"
                    "e=new Event(type,{bubbles:true,cancelable:true});"
                    "Object.defineProperties(e,{touches:{value:active?[t]:[]},targetTouches:{value:active?[t]:[]},changedTouches:{value:[t]}});"
                "}"
                "el.dispatchEvent(e);"
            "}catch(_){}"
        "};"
        "const dispatchPointer=(el,type,x,y,id)=>{"
            "try{"
                "if(typeof PointerEvent==='function'){"
                    "el.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:id,pointerType:'touch',isPrimary:true,clientX:x,clientY:y,pageX:x,pageY:y,screenX:x,screenY:y,buttons:type==='pointerdown'?1:0}));"
                "}"
            "}catch(_){}"
        "};"
        "const tap=(el,x,y)=>{"
            "if(!el)return;"
            "const id=(Date.now()%100000)+1;"
            "const t={identifier:id,target:el,clientX:x,clientY:y,pageX:x,pageY:y,screenX:x,screenY:y};"
            "dispatchPointer(el,'pointerdown',x,y,id);"
            "dispatchTouch(el,'touchstart',t,true);"
            "setTimeout(()=>{"
                "dispatchTouch(el,'touchend',t,false);"
                "dispatchPointer(el,'pointerup',x,y,id);"
            "},12);"
        "};"
        "const processWebGL=(ctx,data)=>{"
            "try{"
                "const el=ctx&&ctx.canvas;if(!el||!data||data.byteLength<160)return;"
                "const rect=el.getBoundingClientRect();if(!rect||rect.width<180||rect.height<180)return;"
                "const parsed=detectAndParse(data);const raw=parsed.boxes;if(!raw||!raw.length)return;"
                "let maxRawX=0,maxRawY=0;"
                "for(const q of raw){if(q.x+q.w>maxRawX)maxRawX=q.x+q.w;if(q.y+q.h>maxRawY)maxRawY=q.y+q.h;}"
                "const needScale=(el.width>0&&rect.width>0&&maxRawX>rect.width*1.15)||(el.height>0&&rect.height>0&&maxRawY>rect.height*1.15);"
                "const scaleX=needScale?(rect.width/el.width):1;"
                "const scaleY=needScale?(rect.height/el.height):1;"
                "const maxX=rect.left+rect.width-8,maxY=rect.top+rect.height-20;"
                "const cur=[];"
                "for(const q of raw){"
                    "const w=q.w*scaleX,h=q.h*scaleY;"
                    "if(w<22||w>180||h<22||h>180)continue;"
                    "const cx=rect.left+(q.x+q.w/2)*scaleX,cy=rect.top+(q.y+q.h/2)*scaleY;"
                    "if(cx>rect.left+8&&cx<maxX&&cy>rect.top+30&&cy<maxY){cur.push({cx,cy,w,h});}"
                "}"
                "if(!cur.length)return;"
                "const cid=el.__afCid||(el.__afCid=Math.random().toString(36).slice(2,7));"
                "const old=state.frames[cid],time=Date.now();"
                "const taps=(old&&old.taps)||{};"
                "if(old&&old.boxes&&old.boxes.length){"
                    "for(const q of cur){"
                        "const hit=old.boxes.some(r=>Math.abs(q.cx-r.cx)<8&&(q.cy-r.cy)>0.3&&(q.cy-r.cy)<45&&Math.abs(q.w-r.w)<12);"
                        "if(hit){"
                            "const tk=Math.round(q.cx/24)+':'+Math.round(q.cy/48);"
                            "if(time-(taps[tk]||0)>160){"
                                "taps[tk]=time;"
                                "setTimeout(()=>tap(el,q.cx,q.cy),0);"
                            "}"
                        "}"
                    "}"
                "}"
                "state.frames[cid]={boxes:cur,taps};"
            "}catch(_){}"
        "};"
        "const hookGL=(P)=>{"
            "if(!P)return;"
            "const orig=P.bufferSubData;"
            "if(orig&&!orig.__afHooked){"
                "const wrapped=function(target,offset,data,...v){"
                    "if(data&&(data instanceof ArrayBuffer||ArrayBuffer.isView(data)))processWebGL(this,data);"
                    "return orig.call(this,target,offset,data,...v);"
                "};"
                "wrapped.__afHooked=1;"
                "P.bufferSubData=wrapped;"
            "}"
        "};"
        "hookGL(window.WebGLRenderingContext&&WebGLRenderingContext.prototype);"
        "hookGL(window.WebGL2RenderingContext&&WebGL2RenderingContext.prototype);"
        "return 'installed_v6';"
    "})()";
    
    void (*runJavaScript)(id, SEL, NSString *, void (^)(id, NSError *)) = (void *)objc_msgSend;
    runJavaScript(webView, evaluate, script, ^(id result, NSError *error) {
        NSLog(@"[AntForestRain] collector: %@%@", result ?: @"", error ? [NSString stringWithFormat:@" error=%@", error] : @"");
#if ENABLE_RAIN_CANVAS_PROBE
        [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🌧 能量雨脚本状态：%@", result ?: (error.localizedDescription ?: @"nil")]];
#endif
#if ENABLE_PROBE_LOGS
        NSString *probeMsg = [NSString stringWithFormat:@"[RAIN-JS] webView=%@ result=%@ err=%@", NSStringFromClass([webView class]), result ?: @"nil", error ? error.localizedDescription : @"none"];
        [[AntForestManager sharedInstance] recordProbeLog:probeMsg];
        [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🌧 探针·能量雨JS注入：%@", result ?: (error.localizedDescription ?: @"nil")]];
#endif
        if ([result isEqual:@"canvas unavailable"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                installEnergyRainCollector(controller);
            });
        }
    });
#if ENABLE_RAIN_CANVAS_PROBE
    NSString *probeScript = @"(()=>{"
        "if(window.__afRainCanvasProbe)return 'probe_already';"
        "window.__afRainCanvasProbe=1;"
        "const P={sub:0,buf:0,d2d:0,samples:[],d2dSamples:[],canvases:[]};"
        "window.__afRainProbeFlush=()=>{"
            "P.canvases=Array.from(document.querySelectorAll('canvas')).map((c,i)=>{"
                "const r=c.getBoundingClientRect();"
                "return i+':'+c.width+'x'+c.height+'@'+Math.round(r.left)+','+Math.round(r.top)+','+Math.round(r.width)+'x'+Math.round(r.height);"
            "});"
            "const out=JSON.stringify({href:location.href,sub:P.sub,buf:P.buf,d2d:P.d2d,canvases:P.canvases,samples:P.samples.slice(0,4),d2dSamples:P.d2dSamples.slice(0,4)});"
            "P.sub=0;P.buf=0;P.d2d=0;P.samples=[];P.d2dSamples=[];"
            "return out;"
        "};"
        "const hookGL=(Pr)=>{"
            "if(!Pr)return;"
            "for(const fn of ['bufferSubData','bufferData']){"
                "const orig=Pr[fn];"
                "if(orig&&!orig.__afP){"
                    "const w=function(...args){"
                        "const data=fn==='bufferSubData'?args[2]:args[1];"
                        "if(fn==='bufferSubData')P.sub++;else P.buf++;"
                        "if(data&&(data instanceof ArrayBuffer||ArrayBuffer.isView(data))&&data.byteLength>=64&&P.samples.length<4){"
                            "try{"
                                "const b=data instanceof ArrayBuffer?data:data.buffer,o=data.byteOffset||0,l=Math.min(20,Math.floor(data.byteLength/4));"
                                "const f=o%4===0?Array.from(new Float32Array(b,o,l)).map(n=>Number.isFinite(n)?Math.round(n*10)/10:'NaN'):[];"
                                "P.samples.push({fn,len:data.byteLength,cw:this.canvas&&this.canvas.width,ch:this.canvas&&this.canvas.height,f});"
                            "}catch(_){}"
                        "}"
                        "return orig.apply(this,args);"
                    "};"
                    "w.__afP=1;Pr[fn]=w;"
                "}"
            "}"
        "};"
        "hookGL(window.WebGLRenderingContext&&WebGLRenderingContext.prototype);"
        "hookGL(window.WebGL2RenderingContext&&WebGL2RenderingContext.prototype);"
        "if(window.CanvasRenderingContext2D&&CanvasRenderingContext2D.prototype.drawImage){"
            "const orig=CanvasRenderingContext2D.prototype.drawImage;"
            "if(!orig.__afP){"
                "const w=function(img,...args){"
                    "P.d2d++;"
                    "if(P.d2dSamples.length<4){"
                        "P.d2dSamples.push({cw:this.canvas&&this.canvas.width,ch:this.canvas&&this.canvas.height,a:args.map(v=>Math.round(v))});"
                    "}"
                    "return orig.call(this,img,...args);"
                "};"
                "w.__afP=1;CanvasRenderingContext2D.prototype.drawImage=w;"
            "}"
        "}"
        "return 'probe_ok';"
    "})()";
    runJavaScript(webView, evaluate, probeScript, ^(id res, NSError *err) {
        [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🌧 画布探针安装：%@", res ?: (err.localizedDescription ?: @"nil")]];
    });
    static const void *rainProbePollKey = &rainProbePollKey;
    if (!objc_getAssociatedObject(controller, rainProbePollKey)) {
        objc_setAssociatedObject(controller, rainProbePollKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak id weakWV = webView;
        for (int sec = 2; sec <= 22; sec += 2) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                id wv = weakWV;
                if (!wv) return;
                runJavaScript(wv, evaluate, @"window.__afRainProbeFlush?window.__afRainProbeFlush():'no_probe'", ^(id res, NSError *err) {
                    if ([res isKindOfClass:NSString.class] && ![(NSString *)res isEqualToString:@"no_probe"]) {
                        [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🌧 画布帧[%ds]：%@", sec, res]];
                    }
                });
            });
        }
    }
#endif
#if ENABLE_PROBE_LOGS
    NSString *domProbe = @"(()=>{try{return JSON.stringify({href:location.href,ready:document.readyState,title:document.title,canvases:document.querySelectorAll('canvas').length,webgl:!!window.WebGLRenderingContext,webgl2:!!window.WebGL2RenderingContext,bodyText:(document.body&&document.body.innerText||'').slice(0,120)})}catch(e){return 'probe_err:'+e}})()";
    runJavaScript(webView, evaluate, domProbe, ^(id result, NSError *error) {
        [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[RAIN-DOM] %@ err=%@", result ?: @"nil", error ? error.localizedDescription : @"none"]];
    });
#endif
}

@interface UITouch (PrivateSynthesis)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)tapCount;
- (void)setIsTap:(BOOL)isTap;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)setPhase:(UITouchPhase)phase;
- (void)setLocationInWindow:(CGPoint)location;
@end

static void simulateNativeTapOnView(UIView *view, CGPoint point) {
    if (!view) return;
    UIView *hitView = [view hitTest:point withEvent:nil] ?: view;
    UIWindow *window = view.window;
    if (!window) {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { window = w; break; }
        }
    }
    if (!window) window = [UIApplication sharedApplication].windows.firstObject;
    CGPoint winPoint = [view convertPoint:point toView:window];
    
    UITouch *touch = [[NSClassFromString(@"UITouch") alloc] init];
    if ([touch respondsToSelector:@selector(setWindow:)]) [touch setWindow:window];
    if ([touch respondsToSelector:@selector(setView:)]) [touch setView:hitView];
    if ([touch respondsToSelector:@selector(setTapCount:)]) [touch setTapCount:1];
    if ([touch respondsToSelector:@selector(setIsTap:)]) [touch setIsTap:YES];
    if ([touch respondsToSelector:@selector(setTimestamp:)]) [touch setTimestamp:[[NSDate date] timeIntervalSince1970]];
    if ([touch respondsToSelector:@selector(setPhase:)]) [touch setPhase:UITouchPhaseBegan];
    if ([touch respondsToSelector:@selector(setLocationInWindow:)]) [touch setLocationInWindow:winPoint];
    
    NSSet *touches = [NSSet setWithObject:touch];
    
    NSMutableSet *recognizers = [NSMutableSet set];
    UIView *v = hitView;
    while (v) {
        if (v.gestureRecognizers) [recognizers addObjectsFromArray:v.gestureRecognizers];
        v = v.superview;
    }
    
    @try {
        [hitView touchesBegan:touches withEvent:nil];
        for (UIGestureRecognizer *gr in recognizers) {
            if ([gr respondsToSelector:@selector(touchesBegan:withEvent:)]) {
                [gr touchesBegan:touches withEvent:nil];
            }
        }
    } @catch (NSException *e) {}
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.04 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([touch respondsToSelector:@selector(setPhase:)]) [touch setPhase:UITouchPhaseEnded];
        if ([touch respondsToSelector:@selector(setTimestamp:)]) [touch setTimestamp:[[NSDate date] timeIntervalSince1970]];
        @try {
            [hitView touchesEnded:touches withEvent:nil];
            for (UIGestureRecognizer *gr in recognizers) {
                if ([gr respondsToSelector:@selector(touchesEnded:withEvent:)]) {
                    [gr touchesEnded:touches withEvent:nil];
                }
            }
        } @catch (NSException *e) {}
    });
}

static void dismissFriendAnimalPopup(id controller) {
    if (!controller) return;
    id webView = findWebViewInController(controller);
    if (!webView) return;
    SEL evaluate = @selector(evaluateJavaScript:completionHandler:);
    if ([webView respondsToSelector:evaluate]) {
        NSString *js = @"(function(){"
        "var mask = document.querySelector('[class*=\"mask\"],[class*=\"modal\"],[class*=\"dialog\"],[class*=\"popup\"],[role=\"dialog\"]');"
        "if(!mask) return 'no_modal';"
        "var maskText = (mask.innerText || mask.textContent || '').trim();"
        "if(!maskText.includes('嗨，我是') && !maskText.includes('河姆渡福猪') && !maskText.includes('帮主人自动找能量')) return 'no_friend_animal_modal';"
        "var closeEls = Array.from(mask.querySelectorAll('button,a,div,span,img,svg,[role=\"button\"]')).filter(function(el){"
        "  var clz = (el.className || '').toString().toLowerCase();"
        "  var src = (el.src || el.getAttribute('src') || '').toLowerCase();"
        "  var aria = (el.getAttribute('aria-label') || '').toLowerCase();"
        "  var txt = (el.innerText || el.textContent || '').trim();"
        "  return clz.includes('close') || src.includes('close') || aria.includes('关') || aria.includes('close') || txt === '✕' || txt === '×' || txt === 'X' || txt === '我知道了';"
        "});"
        "if(closeEls.length > 0){"
        "  try{ closeEls[0].click(); }catch(_){}"
        "  return 'closed';"
        "}"
        "return 'no_close_btn';"
        "})();";
        void (*runJavaScript)(id, SEL, NSString *, void (^)(id, NSError *)) = (void *)objc_msgSend;
        runJavaScript(webView, evaluate, js, ^(id result, NSError *error) {});
    }
}

static void collectAnimalEnergyAtHome(__unused id controller) {
    // 保护地巡护能量由 AntForestManager 在后台通过官方静默 RPC (collectAnimalRobEnergy / collectAnimalEnergy / receiveAnimalEnergy) 安全收取，
    // 严禁在森林首页通过 DOM 盲扫点击气泡，彻底避免误触跳转其他页面（如活动卡片、排行榜等）。
}

static void installForestHomeCollector(__unused id controller) {
}

static BOOL isNewPatrolURL(NSURL *url, id controller) {
    NSString *str = url.absoluteString ? url.absoluteString : @"";
    NSString *lowerStr = [str lowercaseString];
    if ([str containsString:@"180020010001293606"] ||
        [str containsString:@"2060090000398301"] ||
        [lowerStr containsString:@"forest-guardian"] ||
        [lowerStr containsString:@"guardian"] ||
        [lowerStr containsString:@"monopoly"] ||
        [lowerStr containsString:@"patrol"] ||
        [lowerStr containsString:@"antisle"] ||
        [lowerStr containsString:@"hsdwy"]) {
        return YES;
    }
    for (NSString *sel in @[@"appId", @"appID", @"currentAppId", @"appName", @"name", @"title"]) {
        SEL s = NSSelectorFromString(sel);
        if ([controller respondsToSelector:s]) {
            id val = ((id (*)(id, SEL))objc_msgSend)(controller, s);
            NSString *valStr = [val isKindOfClass:NSString.class] ? val : [val description];
            NSString *lowerVal = [valStr lowercaseString];
            if ([valStr containsString:@"180020010001293606"] ||
                [valStr containsString:@"2060090000398301"] ||
                [lowerVal containsString:@"monopoly"] ||
                [lowerVal containsString:@"patrol"] ||
                [lowerVal containsString:@"antisle"] ||
                [lowerVal containsString:@"hsdwy"] ||
                [valStr containsString:@"保护地"] ||
                [valStr containsString:@"巡护"] ||
                [valStr containsString:@"大富翁"] ||
                [valStr containsString:@"南京红山"] ||
                [valStr containsString:@"红山动物园"]) return YES;
        }
    }
    return NO;
}

static BOOL isPatrolURL(NSURL *url, id controller) {
    return isNewPatrolURL(url, controller);
}

static void installMonopolyAutoPilot(id controller) {
    id webView = findWebViewInController(controller);
    SEL evaluate = @selector(evaluateJavaScript:completionHandler:);
    if (![webView respondsToSelector:evaluate]) return;
    
    NSString *script = @"(()=>{if(window.__afMonopolyInstalled)return'already';"
    "window.__afMonopolyInstalled=true;"
    "function sendLog(data){try{console.log('PATROL_LOG:'+JSON.stringify(data))}catch(e){}};"
    "let state={diceCount:-1,isBusy:false,lastActionTime:0,reportedDone:false};"
    "let openedDrawerOnce=false;"
    "function triggerTap(el){"
    "if(!el)return;"
    "const r=el.getBoundingClientRect();"
    "const x=Math.round(r.left+r.width/2);"
    "const y=Math.round(r.top+r.height/2);"
    "const clickTarget=el.closest('button,a,[role=\"button\"],[class*=\"btn\"],[class*=\"button\"]')||el;"
    "try{if(typeof clickTarget.click==='function'){clickTarget.click();return;}}catch(_){}"
    "try{"
    "if(window.TouchEvent&&window.Touch){"
    "const touch=new Touch({identifier:Date.now(),target:clickTarget,clientX:x,clientY:y,screenX:x,screenY:y,pageX:x,pageY:y});"
    "clickTarget.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[touch],targetTouches:[touch],changedTouches:[touch]}));"
    "clickTarget.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[touch]}));"
    "return;"
    "}"
    "}catch(_){}"
    "try{"
    "const mOpts={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y,pageX:x,pageY:y,screenX:x,screenY:y};"
    "clickTarget.dispatchEvent(new MouseEvent('click',mOpts));"
    "}catch(_){}"
    "}"
    "function findAndClick(keywords,minTop,maxTop){"
    "const els=Array.from(document.querySelectorAll('button,a,[role=\"button\"],[class*=\"btn\"],[class*=\"button\"],div,span,p'));"
    "for(let kw of keywords){"
    "for(let el of els){"
    "const rect=el.getBoundingClientRect();"
    "if(rect.width<=0||rect.height<=0||rect.height>140||rect.top<(minTop||50))continue;"
    "if(maxTop&&rect.bottom>maxTop)continue;"
    "const txt=(el.innerText||el.textContent||'').trim();"
    "const aria=(el.getAttribute('aria-label')||'').trim();"
    "if(txt===kw||aria===kw||(kw.length>=2&&(txt===' '+kw||txt===kw+' '||txt==='【'+kw+'】'))){triggerTap(el);return kw;}"
    "if(kw.length>=2&&(txt.startsWith(kw)||txt.endsWith(kw)||(kw==='GO'&&txt.toUpperCase()==='GO')||(kw==='前进'&&txt==='前进'))){triggerTap(el);return kw;}"
    "}}"
    "return null;}"
    "function tryOpenDrawerOnce(){"
    "if(window.__afMonopolyDrawerEverOpened)return;"
    "const isDrawerOpen=Array.from(document.querySelectorAll('*')).some(el=>{"
    "const t=(el.innerText||el.textContent||'').trim();"
    "return t==='做任务领骰子'||t==='做任务得机会'||t==='更多巡护步数'||t==='巡护任务'||t==='做任务领步数'||t.includes('做任务领骰子')||t.includes('更多巡护步数');"
    "});"
    "if(isDrawerOpen){window.__afMonopolyDrawerEverOpened=true;return;}"
    "const kw=findAndClick(['更多步数','更多巡护步数','领步数','赚步数','做任务领步数','做任务领骰子','做任务得机会','领骰子','做任务','巡护步数','巡护任务'],50);"
    "if(kw){window.__afMonopolyDrawerEverOpened=true;sendLog({type:'STATUS',msg:'保护地大富翁：已自动点击【'+kw+'】展开步数任务抽屉'});}"
    "}"
    "function checkIsOutOfDice(){"
    "if(state.diceCount===0)return true;"
    "const isTaskDrawerVisible=Array.from(document.querySelectorAll('*')).some(el=>{"
    "const t=(el.innerText||el.textContent||'').trim();"
    "return t==='做任务领骰子'||t==='做任务得机会'||t==='更多巡护步数'||t==='巡护任务'||t==='领骰子'||t.includes('做任务领骰子')||t.includes('更多巡护步数');"
    "});"
    "if(isTaskDrawerVisible){state.diceCount=0;return true;}"
    "const h=window.innerHeight;"
    "const bottomEls=Array.from(document.querySelectorAll('*')).filter(el=>{"
    "const r=el.getBoundingClientRect();"
    "return r.top>h*0.4&&r.width>0&&r.height>0&&r.width<120&&r.height<60;"
    "});"
    "for(let el of bottomEls){"
    "const t=(el.innerText||el.textContent||'').trim();"
    "if(t==='0'||t==='0个'||t==='x0'||t==='X0'||t==='0/5'||t==='0次'||t==='0个骰子'){state.diceCount=0;return true;}"
    "const m=t.match(/^[xX]?(\\d+)(?:个|次)?$/);"
    "if(m){const c=parseInt(m[1],10);if(c===0){state.diceCount=0;return true;}else if(c>0&&c<100){state.diceCount=c;}}"
    "}"
    "return false;"
    "}"
    "function monopolyStep(){"
    "if(state.isBusy)return;"
    "const now=Date.now();"
    "if(now-state.lastActionTime<1200)return;"
    "const evBtn=findAndClick(['跳过','开心收下','立即收下','收下动物','收下勋章','我知道了','确定','好的'],70);"
    "if(evBtn){"
    "state.isBusy=true;state.lastActionTime=now;"
    "sendLog({type:'STATUS',msg:'保护地大富翁：自动点击【'+evBtn+'】推进事件'});"
    "setTimeout(()=>{state.isBusy=false;},1500);"
    "return;"
    "}"
    // 新版巡护地：不自动关闭弹窗，允许用户自由查看“更多步数”与任务列表
    "if(checkIsOutOfDice()){"
    "if(!state.reportedDone){"
    "state.reportedDone=true;"
    "sendLog({type:'STATUS',msg:'保护地大富翁：今日巡护骰子已全部用尽，巡护圆满完成！'});"
    "}"
    "return;"
    "}"
    // 新版巡护地：保留自动做任务与弹窗事件处理，GO 摇骰子由用户手动点击
    "}"
    "function hookBridge(){"
    "if(!window.AlipayJSBridge||!window.AlipayJSBridge.call)return;"
    "if(window.__afMonopolyHooked)return;"
    "window.__afMonopolyHooked=true;"
    "const _call=window.AlipayJSBridge.call;"
    "window.AlipayJSBridge.call=function(name,params,cb){"
    "if(name==='rpc'&&params&&params.operationType){"
    "const origCb=cb;"
    "cb=function(res){"
    "let dc=undefined;"
    "if(res){"
    "if(res.totalDiceCount!==undefined)dc=Number(res.totalDiceCount);"
    "else if(res.resData&&res.resData.totalDiceCount!==undefined)dc=Number(res.resData.totalDiceCount);"
    "else if(res.diceCount!==undefined)dc=Number(res.diceCount);"
    "else if(res.resData&&res.resData.diceCount!==undefined)dc=Number(res.resData.diceCount);"
    "}"
    "if(dc!==undefined){"
    "state.diceCount=dc;"
    "if(dc===0&&!state.reportedDone){state.reportedDone=true;sendLog({type:'STATUS',msg:'保护地大富翁：今日巡护骰子已全部用尽，巡护圆满完成！'});}"
    "}"
    "setTimeout(monopolyStep,500);"
    "if(origCb)origCb(res);"
    "};"
    "}"
    "return _call.apply(window.AlipayJSBridge,[name,params,cb]);"
    "};"
    "}"
    "hookBridge();"
    "setTimeout(tryOpenDrawerOnce,600);"
    "setTimeout(monopolyStep,600);"
    "setInterval(monopolyStep,1200);"
    "sendLog({type:'STATUS',msg:'保护地大富翁：自动掷骰巡护已就绪'});"
    "return'monopoly-autopilot-installed';})()";
    
    void (*runJavaScript)(id, SEL, NSString *, void (^)(id, NSError *)) = (void *)objc_msgSend;
    runJavaScript(webView, evaluate, script, ^(id result, NSError *error) {
        NSLog(@"[AntForestPatrol] monopoly hook result: %@ error: %@", result, error);
    });
}

static void installPatrolAutoPilot(id controller) {
    NSURL *curUrl = urlFromController(controller);
    if (isNewPatrolURL(curUrl, controller)) {
        if ([AntForestManager sharedInstance].enableAutoPatrolNew) {
            installMonopolyAutoPilot(controller);
        }
    }
}

static void installEarnEnergyCollector(id controller) {
    static const void *collectorKey = &collectorKey;
    if (objc_getAssociatedObject(controller, collectorKey)) return;
    objc_setAssociatedObject(controller, collectorKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id webView = [controller respondsToSelector:@selector(webView)] ? ((id (*)(id, SEL))objc_msgSend)(controller, @selector(webView)) : findWebViewInController(controller);
    SEL evaluate = @selector(evaluateJavaScript:completionHandler:);
    if (![webView respondsToSelector:evaluate]) return;
    NSString *script = @"(()=>{if(window.__antForestEarnCollectorInstalled)return 'installed';window.__antForestEarnCollectorInstalled=1;function initEarn(){const c=document.getElementById('J_treeCanvas')||document.querySelector('canvas');if(!c)return false;const p={active:true,hits:[]};window.__antForestEarnCollector=p;const tap=r=>{if(!p.active)return;const now=Date.now(),x=r.x+r.w/2,y=r.y+r.h/2,old=p.hits.find(q=>Math.abs(q.x-x)<55&&Math.abs(q.y-y)<80&&now-q.t<850);if(old)return;p.hits=p.hits.filter(q=>now-q.t<850);p.hits.push({x,y,t:now});const b=c.getBoundingClientRect(),cx=b.left+x*b.width/c.width,cy=b.top+y*b.height/c.height,t={identifier:now%1000000,target:c,clientX:cx,clientY:cy,pageX:cx,pageY:cy,screenX:cx,screenY:cy};try{const q=new Touch(t);c.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[q],targetTouches:[q],changedTouches:[q]}));setTimeout(()=>c.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[q]})),12)}catch(_){}};const rect=d=>{try{if(!d||d.byteLength!==192)return null;const f=new Float32Array(d.buffer||d,d.byteOffset||0,24),xs=[f[0],f[6],f[12],f[18]],ys=[f[1],f[7],f[13],f[19]];if(!xs.every(Number.isFinite)||!ys.every(Number.isFinite))return null;const x=Math.min(...xs),y=Math.min(...ys),w=Math.max(...xs)-x,h=Math.max(...ys)-y;return w>=70&&w<=130&&h>=70&&h<=130?{x,y,w,h}:null}catch(_){return null}};const b=window.AlipayJSBridge;if(b&&b.call&&!b.__afEarnCollector){b.__afEarnCollector=1;const f=b.call;b.call=function(handler,data){if(/settlementWhackMole/.test(String(data&&data.operationType||'')))p.active=false;return f.apply(this,arguments)}}const hook=P=>{if(!P||P.__afEarnCollector)return;P.__afEarnCollector=1;const f=P.bufferSubData;if(f)P.bufferSubData=function(target,offset,data,...a){const r=this.canvas===c&&rect(data);if(r)tap(r);return f.call(this,target,offset,data,...a)}};hook(window.WebGLRenderingContext&&WebGLRenderingContext.prototype);hook(window.WebGL2RenderingContext&&WebGL2RenderingContext.prototype);return true}if(!initEarn()){const timer=setInterval(()=>{if(initEarn())clearInterval(timer)},300)}return 'installed'})()";
    void (*runJavaScript)(id, SEL, NSString *, void (^)(id, NSError *)) = (void *)objc_msgSend;
    runJavaScript(webView, evaluate, script, ^(id result, NSError *error) {
        if (error || ![result isEqual:@"installed"]) {
            objc_setAssociatedObject(controller, collectorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ installEarnEnergyCollector(controller); });
        }
    });
}

@interface AntForestLogPanel : UIViewController <UITableViewDataSource>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *todayLabel;
@property (nonatomic, strong) UILabel *totalLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *intervalButton;
@end

@interface AntForestSchedulePanel : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIDatePicker *picker;
@property (nonatomic, strong) UIButton *saveButton;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic) NSInteger editingIndex;
@end

@interface AntForestIntervalPanel : UIViewController
@end

@interface AntForestStepSimulatorPanel : UIViewController
@property (nonatomic, strong) UISwitch *enabledSwitch;
@property (nonatomic, strong) UITextField *minField;
@property (nonatomic, strong) UITextField *maxField;
@property (nonatomic, strong) UISegmentedControl *modeControl;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@interface AntForestChangelogPanel : UIViewController
@end

@interface AntForestSettingsPanel : UIViewController
@property (nonatomic, strong) UIButton *rewardButton;
@property (nonatomic, strong) UIButton *rainGrantButton;
@property (nonatomic, strong) UIButton *manorHireButton;
@property (nonatomic, strong) UILabel *speedModeDetailLabel;
@property (nonatomic, strong) UIButton *riskCooldownButton;
@end

@interface AntForestRainGrantPanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray<NSString *> *friendIds;
@property (nonatomic, strong) NSArray<NSString *> *filteredFriendIds;
@property (nonatomic, strong) UISearchController *searchController;
@end

@interface AntForestManorHirePanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray<NSString *> *friendIds;
@property (nonatomic, strong) NSArray<NSString *> *filteredFriendIds;
@property (nonatomic, strong) UISearchController *searchController;
@end

@interface AntForestWaterPanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray<NSString *> *friendIds;
@property (nonatomic, strong) NSArray<NSString *> *filteredFriendIds;
@property (nonatomic, strong) UISearchController *searchController;
@end

@interface AntForestWaterSchedulePanel : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIDatePicker *picker;
@property (nonatomic, strong) UIButton *saveButton;
@property (nonatomic) NSInteger editingIndex;
@end

@implementation AntForestIntervalPanel
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UIButton *backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [backButton setTitle:@"返回" forState:UIControlStateNormal];
    backButton.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    backButton.translatesAutoresizingMaskIntoConstraints = NO;
    [backButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { [self dismissViewControllerAnimated:YES completion:nil]; }] forControlEvents:UIControlEventTouchUpInside];
    UILabel *title = [[UILabel alloc] init]; title.text = @"后台循环间隔"; title.font = [UIFont boldSystemFontOfSize:20]; title.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *hint = [[UILabel alloc] init]; hint.text = @"每隔设定时长自动巡检收能量、照看蚂蚁庄园并执行日常任务（需保持在森林页或配合真后台保活）"; hint.font = [UIFont systemFontOfSize:13]; hint.textColor = UIColor.secondaryLabelColor; hint.numberOfLines = 0; hint.textAlignment = NSTextAlignmentCenter; hint.translatesAutoresizingMaskIntoConstraints = NO;
    UISlider *slider = [[UISlider alloc] init]; slider.minimumValue = 1; slider.maximumValue = 60; slider.value = [NSUserDefaults.standardUserDefaults integerForKey:@"backgroundIntervalMinutes"] ?: 5; slider.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *value = [[UILabel alloc] init]; value.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold]; value.textColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0]; value.translatesAutoresizingMaskIntoConstraints = NO;
    void (^update)(void) = ^{ value.text = [NSString stringWithFormat:@"%d 分钟", (int)lroundf(slider.value)]; };
    update();
    [slider addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { slider.value = roundf(slider.value); update(); }] forControlEvents:UIControlEventValueChanged];
    UIButton *save = [UIButton buttonWithType:UIButtonTypeSystem]; [save setTitle:@"保存" forState:UIControlStateNormal]; save.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]; save.translatesAutoresizingMaskIntoConstraints = NO;
    [save addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { NSInteger minutes = lroundf(slider.value); AntForestManager *manager = AntForestManager.sharedInstance; manager.collectInterval = minutes * 60; [NSUserDefaults.standardUserDefaults setInteger:minutes forKey:@"backgroundIntervalMinutes"]; if ([manager hasAnyAutomationEnabled] && manager.enableBackgroundLoop) [manager startAutoCollectTimerWithInterval:manager.collectInterval]; [self dismissViewControllerAnimated:YES completion:nil]; }] forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:backButton]; [self.view addSubview:title]; [self.view addSubview:hint]; [self.view addSubview:slider]; [self.view addSubview:value]; [self.view addSubview:save];
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20], [title.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [backButton.centerYAnchor constraintEqualToAnchor:title.centerYAnchor], [backButton.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
        [hint.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12], [hint.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24], [hint.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [value.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:18], [value.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [slider.topAnchor constraintEqualToAnchor:value.bottomAnchor constant:20], [slider.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:28], [slider.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-28],
        [save.topAnchor constraintEqualToAnchor:slider.bottomAnchor constant:24], [save.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];
}
@end

@implementation AntForestSchedulePanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"定时收取设置";
    self.editingIndex = NSNotFound;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    UIView *enabledCard = [[UIView alloc] init]; enabledCard.backgroundColor = UIColor.systemBackgroundColor; enabledCard.layer.cornerRadius = 16; enabledCard.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *enabledTitle = [[UILabel alloc] init]; enabledTitle.text = @"启用每日定时收取"; enabledTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; enabledTitle.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *enabledDetail = [[UILabel alloc] init]; enabledDetail.text = @"仅收取好友与自己的成熟能量"; enabledDetail.font = [UIFont systemFontOfSize:12]; enabledDetail.textColor = UIColor.secondaryLabelColor; enabledDetail.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *enabled = [[UISwitch alloc] init]; enabled.on = [AntForestManager sharedInstance].enableScheduledCollect; [enabled addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged]; enabled.translatesAutoresizingMaskIntoConstraints = NO;
    [enabledCard addSubview:enabledTitle]; [enabledCard addSubview:enabledDetail]; [enabledCard addSubview:enabled];

    self.picker = [[UIDatePicker alloc] init];
    self.picker.datePickerMode = UIDatePickerModeTime;
    if (@available(iOS 13.4, *)) {
        self.picker.preferredDatePickerStyle = UIDatePickerStyleCompact;
    }
    self.saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.saveButton setTitle:@"添加时间" forState:UIControlStateNormal];
    self.saveButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.saveButton.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    [self.saveButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.saveButton.layer.cornerRadius = 8;
    self.saveButton.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    [self.saveButton addTarget:self action:@selector(addTime) forControlEvents:UIControlEventTouchUpInside];

    UIView *addCard = [[UIView alloc] init]; addCard.backgroundColor = UIColor.systemBackgroundColor; addCard.layer.cornerRadius = 16; addCard.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *addTitle = [[UILabel alloc] init]; addTitle.text = @"添加定时收取时间"; addTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; addTitle.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[self.picker, self.saveButton]];
    bar.spacing = 16; bar.alignment = UIStackViewAlignmentCenter; bar.translatesAutoresizingMaskIntoConstraints = NO;
    [addCard addSubview:addTitle]; [addCard addSubview:bar];

    UILabel *sectionTitle = [[UILabel alloc] init]; sectionTitle.text = @"已添加的定时时间"; sectionTitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; sectionTitle.textColor = UIColor.secondaryLabelColor; sectionTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self; self.tableView.delegate = self; self.tableView.backgroundColor = UIColor.clearColor; self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.emptyLabel = [[UILabel alloc] init]; self.emptyLabel.text = @"尚未添加定时任务"; self.emptyLabel.font = [UIFont systemFontOfSize:14]; self.emptyLabel.textColor = UIColor.secondaryLabelColor; self.emptyLabel.textAlignment = NSTextAlignmentCenter; self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:enabledCard]; [self.view addSubview:addCard]; [self.view addSubview:sectionTitle]; [self.view addSubview:self.tableView]; [self.view addSubview:self.emptyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [enabledCard.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16], [enabledCard.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16], [enabledCard.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16], [enabledCard.heightAnchor constraintEqualToConstant:70],
        [enabledTitle.topAnchor constraintEqualToAnchor:enabledCard.topAnchor constant:14], [enabledTitle.leadingAnchor constraintEqualToAnchor:enabledCard.leadingAnchor constant:16],
        [enabledDetail.topAnchor constraintEqualToAnchor:enabledTitle.bottomAnchor constant:4], [enabledDetail.leadingAnchor constraintEqualToAnchor:enabledTitle.leadingAnchor],
        [enabled.centerYAnchor constraintEqualToAnchor:enabledCard.centerYAnchor], [enabled.trailingAnchor constraintEqualToAnchor:enabledCard.trailingAnchor constant:-16],
        [addCard.topAnchor constraintEqualToAnchor:enabledCard.bottomAnchor constant:12], [addCard.leadingAnchor constraintEqualToAnchor:enabledCard.leadingAnchor], [addCard.trailingAnchor constraintEqualToAnchor:enabledCard.trailingAnchor], [addCard.heightAnchor constraintEqualToConstant:74],
        [addTitle.topAnchor constraintEqualToAnchor:addCard.topAnchor constant:12], [addTitle.leadingAnchor constraintEqualToAnchor:addCard.leadingAnchor constant:16],
        [bar.topAnchor constraintEqualToAnchor:addTitle.bottomAnchor constant:6], [bar.leadingAnchor constraintEqualToAnchor:addCard.leadingAnchor constant:16],
        [sectionTitle.topAnchor constraintEqualToAnchor:addCard.bottomAnchor constant:18], [sectionTitle.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [self.tableView.topAnchor constraintEqualToAnchor:sectionTitle.bottomAnchor constant:2],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.emptyLabel.topAnchor constraintEqualToAnchor:sectionTitle.bottomAnchor constant:38], [self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];
    [self updateEmptyState];
}

- (void)close {
    if (self.navigationController.viewControllers.count > 1) [self.navigationController popViewControllerAnimated:YES];
    else [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)updateEmptyState { self.emptyLabel.hidden = [AntForestManager sharedInstance].scheduledTimes.count > 0; }
- (void)toggle:(UISwitch *)sender {
    AntForestManager *manager = AntForestManager.sharedInstance;
    manager.enableScheduledCollect = sender.on;
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableScheduledCollect"];
    if (sender.on) [manager startScheduledCollectTimer]; else { [manager.scheduledCollectTimer invalidate]; manager.scheduledCollectTimer = nil; }
}
- (void)addTime {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init]; formatter.dateFormat = @"HH:mm";
    NSString *time = [formatter stringFromDate:self.picker.date];
    NSMutableArray *times = [[AntForestManager sharedInstance].scheduledTimes mutableCopy] ?: NSMutableArray.array;
    if (self.editingIndex != NSNotFound) [times removeObjectAtIndex:self.editingIndex];
    if (![times containsObject:time]) [times addObject:time];
    [times sortUsingSelector:@selector(compare:)];
    [AntForestManager sharedInstance].scheduledTimes = times;
    [NSUserDefaults.standardUserDefaults setObject:times forKey:@"scheduledCollectTimes"];
    self.editingIndex = NSNotFound;
    [self.saveButton setTitle:@"添加时间" forState:UIControlStateNormal];
    [self.tableView reloadData];
    [self updateEmptyState];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return [AntForestManager sharedInstance].scheduledTimes.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"time"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"time"];
    NSString *timeStr = [AntForestManager sharedInstance].scheduledTimes[indexPath.row];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:timeStr attributes:@{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:18 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: UIColor.labelColor
    }];
    NSAttributedString *hint = [[NSAttributedString alloc] initWithString:@"   点击修改" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor
    }];
    [attr appendAttributedString:hint];
    cell.textLabel.attributedText = attr;
    cell.imageView.image = [UIImage systemImageNamed:@"clock.fill"];
    cell.imageView.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    
    UIButton *trashBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    trashBtn.frame = CGRectMake(0, 0, 36, 36);
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
    [trashBtn setImage:[UIImage systemImageNamed:@"trash" withConfiguration:config] forState:UIControlStateNormal];
    trashBtn.tintColor = [UIColor colorWithRed:0.90 green:0.25 blue:0.25 alpha:1.0];
    trashBtn.tag = indexPath.row;
    [trashBtn addTarget:self action:@selector(handleDeleteButton:) forControlEvents:UIControlEventTouchUpInside];
    cell.accessoryView = trashBtn;
    return cell;
}
- (void)handleDeleteButton:(UIButton *)sender {
    NSInteger row = sender.tag;
    NSMutableArray *times = [[AntForestManager sharedInstance].scheduledTimes mutableCopy];
    if (row < times.count) {
        [times removeObjectAtIndex:row];
        [AntForestManager sharedInstance].scheduledTimes = times;
        [NSUserDefaults.standardUserDefaults setObject:times forKey:@"scheduledCollectTimes"];
        [self.tableView reloadData];
        [self updateEmptyState];
    }
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *currentTime = [AntForestManager sharedInstance].scheduledTimes[indexPath.row];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"HH:mm";
    NSDate *currentDate = [formatter dateFromString:currentTime] ?: [NSDate date];
    
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"修改定时收取时间"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.preferredContentSize = CGSizeMake(270, 160);
    UIDatePicker *picker = [[UIDatePicker alloc] initWithFrame:CGRectMake(0, 0, 270, 160)];
    picker.datePickerMode = UIDatePickerModeTime;
    if (@available(iOS 13.4, *)) {
        picker.preferredDatePickerStyle = UIDatePickerStyleWheels;
    }
    picker.date = currentDate;
    [vc.view addSubview:picker];
    [alert setValue:vc forKey:@"contentViewController"];
    
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存修改" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSString *newTime = [formatter stringFromDate:picker.date];
        NSMutableArray *times = [[AntForestManager sharedInstance].scheduledTimes mutableCopy] ?: NSMutableArray.array;
        if (indexPath.row < times.count) {
            [times removeObjectAtIndex:indexPath.row];
        }
        if (![times containsObject:newTime]) {
            [times addObject:newTime];
        }
        [times sortUsingSelector:@selector(compare:)];
        [AntForestManager sharedInstance].scheduledTimes = times;
        [NSUserDefaults.standardUserDefaults setObject:times forKey:@"scheduledCollectTimes"];
        [weakSelf.tableView reloadData];
        [weakSelf updateEmptyState];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSMutableArray *times = [[AntForestManager sharedInstance].scheduledTimes mutableCopy]; [times removeObjectAtIndex:indexPath.row]; [AntForestManager sharedInstance].scheduledTimes = times; [NSUserDefaults.standardUserDefaults setObject:times forKey:@"scheduledCollectTimes"]; [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    [self updateEmptyState];
}
@end

@implementation AntForestWaterSchedulePanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"定时浇水设置";
    self.editingIndex = NSNotFound;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    
    UIView *addCard = [[UIView alloc] init]; addCard.backgroundColor = UIColor.systemBackgroundColor; addCard.layer.cornerRadius = 16; addCard.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *addTitle = [[UILabel alloc] init]; addTitle.text = @"添加定时浇水时间"; addTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; addTitle.translatesAutoresizingMaskIntoConstraints = NO;
    
    self.picker = [[UIDatePicker alloc] init]; self.picker.datePickerMode = UIDatePickerModeTime;
    if (@available(iOS 13.4, *)) {
        self.picker.preferredDatePickerStyle = UIDatePickerStyleCompact;
    }
    self.saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.saveButton setTitle:@"添加时间" forState:UIControlStateNormal];
    self.saveButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.saveButton.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    [self.saveButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.saveButton.layer.cornerRadius = 8;
    self.saveButton.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    [self.saveButton addTarget:self action:@selector(addTime) forControlEvents:UIControlEventTouchUpInside];
    
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[self.picker, self.saveButton]];
    bar.spacing = 16; bar.alignment = UIStackViewAlignmentCenter; bar.translatesAutoresizingMaskIntoConstraints = NO;
    [addCard addSubview:addTitle]; [addCard addSubview:bar];
    
    UILabel *sectionTitle = [[UILabel alloc] init]; sectionTitle.text = @"已添加的定时时间"; sectionTitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; sectionTitle.textColor = UIColor.secondaryLabelColor; sectionTitle.translatesAutoresizingMaskIntoConstraints = NO;
    
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self; self.tableView.delegate = self; self.tableView.backgroundColor = UIColor.clearColor; self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self.view addSubview:addCard]; [self.view addSubview:sectionTitle]; [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [addCard.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16],
        [addCard.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [addCard.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [addCard.heightAnchor constraintEqualToConstant:74],
        [addTitle.topAnchor constraintEqualToAnchor:addCard.topAnchor constant:12],
        [addTitle.leadingAnchor constraintEqualToAnchor:addCard.leadingAnchor constant:16],
        [bar.topAnchor constraintEqualToAnchor:addTitle.bottomAnchor constant:6],
        [bar.leadingAnchor constraintEqualToAnchor:addCard.leadingAnchor constant:16],
        [sectionTitle.topAnchor constraintEqualToAnchor:addCard.bottomAnchor constant:18],
        [sectionTitle.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [self.tableView.topAnchor constraintEqualToAnchor:sectionTitle.bottomAnchor constant:2],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)close { [self.navigationController popViewControllerAnimated:YES]; }
- (void)addTime {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init]; formatter.dateFormat = @"HH:mm";
    NSString *time = [formatter stringFromDate:self.picker.date];
    NSMutableArray *times = [AntForestManager.sharedInstance.waterScheduledTimes mutableCopy] ?: NSMutableArray.array;
    if (self.editingIndex != NSNotFound) [times removeObjectAtIndex:self.editingIndex];
    if (![times containsObject:time]) [times addObject:time];
    [times sortUsingSelector:@selector(compare:)];
    AntForestManager.sharedInstance.waterScheduledTimes = times;
    [NSUserDefaults.standardUserDefaults setObject:times forKey:@"waterScheduledTimes"];
    self.editingIndex = NSNotFound;
    [self.saveButton setTitle:@"添加时间" forState:UIControlStateNormal];
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return AntForestManager.sharedInstance.waterScheduledTimes.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"waterTime"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"waterTime"];
    NSString *timeStr = AntForestManager.sharedInstance.waterScheduledTimes[indexPath.row];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:timeStr attributes:@{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:18 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: UIColor.labelColor
    }];
    NSAttributedString *hint = [[NSAttributedString alloc] initWithString:@"   点击修改" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor
    }];
    [attr appendAttributedString:hint];
    cell.textLabel.attributedText = attr;
    cell.imageView.image = [UIImage systemImageNamed:@"clock.fill"];
    cell.imageView.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    
    UIButton *trashBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    trashBtn.frame = CGRectMake(0, 0, 36, 36);
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
    [trashBtn setImage:[UIImage systemImageNamed:@"trash" withConfiguration:config] forState:UIControlStateNormal];
    trashBtn.tintColor = [UIColor colorWithRed:0.90 green:0.25 blue:0.25 alpha:1.0];
    trashBtn.tag = indexPath.row;
    [trashBtn addTarget:self action:@selector(handleDeleteButton:) forControlEvents:UIControlEventTouchUpInside];
    cell.accessoryView = trashBtn;
    return cell;
}
- (void)handleDeleteButton:(UIButton *)sender {
    NSInteger row = sender.tag;
    NSMutableArray *times = [AntForestManager.sharedInstance.waterScheduledTimes mutableCopy];
    if (row < times.count) {
        [times removeObjectAtIndex:row];
        AntForestManager.sharedInstance.waterScheduledTimes = times;
        [NSUserDefaults.standardUserDefaults setObject:times forKey:@"waterScheduledTimes"];
        [self.tableView reloadData];
    }
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *currentTime = AntForestManager.sharedInstance.waterScheduledTimes[indexPath.row];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"HH:mm";
    NSDate *currentDate = [formatter dateFromString:currentTime] ?: [NSDate date];
    
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"修改定时浇水时间"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.preferredContentSize = CGSizeMake(270, 160);
    UIDatePicker *picker = [[UIDatePicker alloc] initWithFrame:CGRectMake(0, 0, 270, 160)];
    picker.datePickerMode = UIDatePickerModeTime;
    if (@available(iOS 13.4, *)) {
        picker.preferredDatePickerStyle = UIDatePickerStyleWheels;
    }
    picker.date = currentDate;
    [vc.view addSubview:picker];
    [alert setValue:vc forKey:@"contentViewController"];
    
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存修改" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSString *newTime = [formatter stringFromDate:picker.date];
        NSMutableArray *times = [AntForestManager.sharedInstance.waterScheduledTimes mutableCopy] ?: NSMutableArray.array;
        if (indexPath.row < times.count) {
            [times removeObjectAtIndex:indexPath.row];
        }
        if (![times containsObject:newTime]) {
            [times addObject:newTime];
        }
        [times sortUsingSelector:@selector(compare:)];
        AntForestManager.sharedInstance.waterScheduledTimes = times;
        [NSUserDefaults.standardUserDefaults setObject:times forKey:@"waterScheduledTimes"];
        [weakSelf.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSMutableArray *times = [AntForestManager.sharedInstance.waterScheduledTimes mutableCopy]; [times removeObjectAtIndex:indexPath.row]; AntForestManager.sharedInstance.waterScheduledTimes = times; [NSUserDefaults.standardUserDefaults setObject:times forKey:@"waterScheduledTimes"]; [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
}
@end

@implementation AntForestWaterPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"好友浇水设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"开始浇水" style:UIBarButtonItemStyleDone target:self action:@selector(confirmStart)];
    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil]; self.searchController.searchResultsUpdater = self; self.searchController.obscuresBackgroundDuringPresentation = NO; self.searchController.searchBar.placeholder = @"搜索好友"; self.navigationItem.searchController = self.searchController;
    
    UIView *options = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 300)];
    
    UIView *card1 = [[UIView alloc] init];
    card1.backgroundColor = UIColor.systemBackgroundColor;
    card1.layer.cornerRadius = 16;
    card1.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *launchLabel = [[UILabel alloc] init]; launchLabel.text = @"打开蚂蚁森林自动浇水"; launchLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; launchLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *launchDetail = [[UILabel alloc] init]; launchDetail.text = @"进入森林首页时触发一次"; launchDetail.font = [UIFont systemFontOfSize:12]; launchDetail.textColor = UIColor.secondaryLabelColor; launchDetail.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *launchSwitch = [[UISwitch alloc] init]; launchSwitch.on = AntForestManager.sharedInstance.enableWaterOnLaunch; [launchSwitch addTarget:self action:@selector(toggleWaterOnLaunch:) forControlEvents:UIControlEventValueChanged]; launchSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIView *div1 = [[UIView alloc] init]; div1.backgroundColor = UIColor.systemGray5Color; div1.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *autoLabel = [[UILabel alloc] init]; autoLabel.text = @"启用定时自动浇水"; autoLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; autoLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *autoDetail = [[UILabel alloc] init]; autoDetail.text = @"按设定时刻在后台定时浇水"; autoDetail.font = [UIFont systemFontOfSize:12]; autoDetail.textColor = UIColor.secondaryLabelColor; autoDetail.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *autoSwitch = [[UISwitch alloc] init]; autoSwitch.on = AntForestManager.sharedInstance.enableAutoWater; [autoSwitch addTarget:self action:@selector(toggleAutoWater:) forControlEvents:UIControlEventValueChanged]; autoSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIView *div1b = [[UIView alloc] init]; div1b.backgroundColor = UIColor.systemGray5Color; div1b.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *remindLabel = [[UILabel alloc] init]; remindLabel.text = @"提醒对方来收"; remindLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; remindLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *remindDetail = [[UILabel alloc] init]; remindDetail.text = @"浇水后发送支付宝聊天提醒消息（sendChat=Y）"; remindDetail.font = [UIFont systemFontOfSize:12]; remindDetail.textColor = UIColor.secondaryLabelColor; remindDetail.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *remindSwitch = [[UISwitch alloc] init]; remindSwitch.on = AntForestManager.sharedInstance.waterReminderEnabled; [remindSwitch addTarget:self action:@selector(toggleReminder:) forControlEvents:UIControlEventValueChanged]; remindSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    
    [card1 addSubview:launchLabel]; [card1 addSubview:launchDetail]; [card1 addSubview:launchSwitch];
    [card1 addSubview:div1];
    [card1 addSubview:autoLabel]; [card1 addSubview:autoDetail]; [card1 addSubview:autoSwitch];
    [card1 addSubview:div1b];
    [card1 addSubview:remindLabel]; [card1 addSubview:remindDetail]; [card1 addSubview:remindSwitch];
    
    UIView *card2 = [[UIView alloc] init];
    card2.backgroundColor = UIColor.systemBackgroundColor;
    card2.layer.cornerRadius = 16;
    card2.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *amountTitle = [[UILabel alloc] init]; amountTitle.text = @"每次浇水量"; amountTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; amountTitle.translatesAutoresizingMaskIntoConstraints = NO;
    UISegmentedControl *amount = [[UISegmentedControl alloc] initWithItems:@[@"10g", @"18g", @"33g", @"66g"]];
    NSInteger index = MAX(0, MIN(3, AntForestManager.sharedInstance.waterEnergyId - 39));
    amount.selectedSegmentIndex = index;
    [amount addTarget:self action:@selector(changeAmount:) forControlEvents:UIControlEventValueChanged];
    amount.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIView *div2 = [[UIView alloc] init]; div2.backgroundColor = UIColor.systemGray5Color; div2.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIButton *scheduleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [scheduleBtn setTitle:@"定时浇水设置" forState:UIControlStateNormal];
    scheduleBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    scheduleBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [scheduleBtn addTarget:self action:@selector(showSchedule) forControlEvents:UIControlEventTouchUpInside];
    scheduleBtn.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chevron.tintColor = UIColor.systemGray3Color;
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    
    [card2 addSubview:amountTitle]; [card2 addSubview:amount];
    [card2 addSubview:div2];
    [card2 addSubview:scheduleBtn]; [card2 addSubview:chevron];
    
    [options addSubview:card1]; [options addSubview:card2];
    
    [NSLayoutConstraint activateConstraints:@[
        [card1.topAnchor constraintEqualToAnchor:options.topAnchor constant:10],
        [card1.leadingAnchor constraintEqualToAnchor:options.leadingAnchor constant:16],
        [card1.trailingAnchor constraintEqualToAnchor:options.trailingAnchor constant:-16],
        [card1.heightAnchor constraintEqualToConstant:180],
        
        [launchLabel.topAnchor constraintEqualToAnchor:card1.topAnchor constant:12],
        [launchLabel.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [launchDetail.topAnchor constraintEqualToAnchor:launchLabel.bottomAnchor constant:3],
        [launchDetail.leadingAnchor constraintEqualToAnchor:launchLabel.leadingAnchor],
        [launchSwitch.centerYAnchor constraintEqualToAnchor:launchLabel.bottomAnchor constant:1],
        [launchSwitch.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        
        [div1.topAnchor constraintEqualToAnchor:card1.topAnchor constant:60],
        [div1.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [div1.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        [div1.heightAnchor constraintEqualToConstant:1],
        
        [autoLabel.topAnchor constraintEqualToAnchor:div1.bottomAnchor constant:10],
        [autoLabel.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [autoDetail.topAnchor constraintEqualToAnchor:autoLabel.bottomAnchor constant:3],
        [autoDetail.leadingAnchor constraintEqualToAnchor:autoLabel.leadingAnchor],
        [autoSwitch.centerYAnchor constraintEqualToAnchor:autoLabel.bottomAnchor constant:1],
        [autoSwitch.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        
        [div1b.topAnchor constraintEqualToAnchor:card1.topAnchor constant:120],
        [div1b.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [div1b.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        [div1b.heightAnchor constraintEqualToConstant:1],
        
        [remindLabel.topAnchor constraintEqualToAnchor:div1b.bottomAnchor constant:10],
        [remindLabel.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [remindDetail.topAnchor constraintEqualToAnchor:remindLabel.bottomAnchor constant:3],
        [remindDetail.leadingAnchor constraintEqualToAnchor:remindLabel.leadingAnchor],
        [remindSwitch.centerYAnchor constraintEqualToAnchor:remindLabel.bottomAnchor constant:1],
        [remindSwitch.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        
        [card2.topAnchor constraintEqualToAnchor:card1.bottomAnchor constant:10],
        [card2.leadingAnchor constraintEqualToAnchor:options.leadingAnchor constant:16],
        [card2.trailingAnchor constraintEqualToAnchor:options.trailingAnchor constant:-16],
        [card2.heightAnchor constraintEqualToConstant:98],
        
        [amountTitle.topAnchor constraintEqualToAnchor:card2.topAnchor constant:12],
        [amountTitle.leadingAnchor constraintEqualToAnchor:card2.leadingAnchor constant:16],
        [amount.centerYAnchor constraintEqualToAnchor:amountTitle.centerYAnchor],
        [amount.trailingAnchor constraintEqualToAnchor:card2.trailingAnchor constant:-16],
        [amount.widthAnchor constraintEqualToConstant:200],
        
        [div2.topAnchor constraintEqualToAnchor:card2.topAnchor constant:48],
        [div2.leadingAnchor constraintEqualToAnchor:card2.leadingAnchor constant:16],
        [div2.trailingAnchor constraintEqualToAnchor:card2.trailingAnchor constant:-16],
        [div2.heightAnchor constraintEqualToConstant:1],
        
        [scheduleBtn.topAnchor constraintEqualToAnchor:div2.bottomAnchor constant:8],
        [scheduleBtn.leadingAnchor constraintEqualToAnchor:card2.leadingAnchor constant:16],
        [scheduleBtn.trailingAnchor constraintEqualToAnchor:card2.trailingAnchor constant:-36],
        [scheduleBtn.heightAnchor constraintEqualToConstant:34],
        
        [chevron.centerYAnchor constraintEqualToAnchor:scheduleBtn.centerYAnchor],
        [chevron.trailingAnchor constraintEqualToAnchor:card2.trailingAnchor constant:-16],
    ]];
    
    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped]; self.tableView.dataSource = self; self.tableView.delegate = self; self.tableView.tableHeaderView = options; self.tableView.allowsMultipleSelection = YES; self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView]; [NSLayoutConstraint activateConstraints:@[[self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor], [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor], [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadFriends) name:@"WaterFriendListUpdated" object:nil];
    [self reloadFriends];
}

static NSCache<NSString *, UIImage *> *portFriendAvatarCache(void) {
    static NSCache<NSString *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 400;
    });
    return cache;
}

static UIImage *portCircularImageFrom(UIImage *source, CGFloat size) {
    if (!source) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0.0);
    CGRect rect = CGRectMake(0, 0, size, size);
    [[UIBezierPath bezierPathWithOvalInRect:rect] addClip];
    [source drawInRect:rect];
    UIImage *rounded = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return rounded;
}

static UIImage *portFriendAvatarPlaceholder(void) {
    static UIImage *placeholder = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGFloat size = 34.0;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0.0);
        CGRect rect = CGRectMake(0, 0, size, size);
        [[UIColor colorWithRed:0.89 green:0.95 blue:0.91 alpha:1.0] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:rect] fill];
        UIImage *sym = [UIImage systemImageNamed:@"person.fill"];
        if (sym) {
            UIImage *tinted = [sym imageWithTintColor:[UIColor colorWithRed:0.15 green:0.46 blue:0.28 alpha:1.0] renderingMode:UIImageRenderingModeAlwaysOriginal];
            [tinted drawInRect:CGRectMake(8, 8, size - 16, size - 16)];
        }
        placeholder = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    });
    return placeholder;
}

static const void *kPortFriendCellUidKey = &kPortFriendCellUidKey;

static void portConfigureFriendPickerCell(UITableViewCell *cell, NSString *uid, BOOL selected) {
    AntForestManager *manager = AntForestManager.sharedInstance;
    NSString *fullName = [manager friendDisplayNameForUser:uid];
    cell.textLabel.text = fullName.length ? fullName : @"好友";
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    cell.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    objc_setAssociatedObject(cell, kPortFriendCellUidKey, uid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    
    NSString *avatarUrl = [manager avatarURLForUser:uid];
    if (avatarUrl.length) {
        UIImage *cached = [portFriendAvatarCache() objectForKey:avatarUrl];
        if (cached) {
            cell.imageView.image = cached;
            return;
        }
        cell.imageView.image = portFriendAvatarPlaceholder();
        NSURL *url = [NSURL URLWithString:avatarUrl];
        if (url) {
            __weak UITableViewCell *weakCell = cell;
            NSString *expectedUid = [uid copy];
            NSString *cacheKey = [avatarUrl copy];
            [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
                if (error || !data.length) return;
                UIImage *raw = [UIImage imageWithData:data];
                UIImage *rounded = portCircularImageFrom(raw, 34.0);
                if (!rounded) return;
                [portFriendAvatarCache() setObject:rounded forKey:cacheKey];
                dispatch_async(dispatch_get_main_queue(), ^{
                    UITableViewCell *strongCell = weakCell;
                    if (!strongCell) return;
                    NSString *currentUid = objc_getAssociatedObject(strongCell, kPortFriendCellUidKey);
                    if ([currentUid isEqualToString:expectedUid]) {
                        strongCell.imageView.image = rounded;
                        [strongCell setNeedsLayout];
                    }
                });
            }] resume];
            return;
        }
    }
    cell.imageView.image = portFriendAvatarPlaceholder();
}

static NSArray<NSString *> *portSortedFriendIdsForSelection(NSArray<NSString *> *selectedIds, BOOL includeRankOrder) {
    AntForestManager *manager = AntForestManager.sharedInstance;
    NSMutableSet<NSString *> *candidateSet = [NSMutableSet set];
    for (NSString *uid in manager.friendsRank.allKeys) {
        if (uid.length && ![uid isEqualToString:manager.myUserId]) [candidateSet addObject:uid];
    }
    for (NSString *uid in manager.friendsName.allKeys) {
        if (uid.length && ![uid isEqualToString:manager.myUserId]) [candidateSet addObject:uid];
    }
    for (NSString *uid in selectedIds) {
        if (uid.length && ![uid isEqualToString:manager.myUserId]) [candidateSet addObject:uid];
    }
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (NSString *uid in candidateSet) {
        NSString *name = [manager friendDisplayNameForUser:uid];
        BOOL hasRealName = (name.length > 0 && ![name isEqualToString:@"好友"] && ![name isEqualToString:uid]);
        if (hasRealName || [selectedIds containsObject:uid] || [manager.friendsRank objectForKey:uid] != nil) {
            [ids addObject:uid];
        }
    }
    [ids sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        BOOL selA = [selectedIds containsObject:a];
        BOOL selB = [selectedIds containsObject:b];
        if (selA != selB) return selA ? NSOrderedAscending : NSOrderedDescending;
        NSString *nameA = [manager friendDisplayNameForUser:a] ?: @"";
        NSString *nameB = [manager friendDisplayNameForUser:b] ?: @"";
        BOOL realA = (nameA.length > 0 && ![nameA isEqualToString:@"好友"]);
        BOOL realB = (nameB.length > 0 && ![nameB isEqualToString:@"好友"]);
        if (realA != realB) return realA ? NSOrderedAscending : NSOrderedDescending;
        if (includeRankOrder) {
            NSInteger rA = manager.friendsRank[a] ? [manager.friendsRank[a] integerValue] : NSIntegerMax;
            NSInteger rB = manager.friendsRank[b] ? [manager.friendsRank[b] integerValue] : NSIntegerMax;
            if (rA != rB) return rA < rB ? NSOrderedAscending : NSOrderedDescending;
        }
        return [nameA localizedCompare:nameB];
    }];
    return ids;
}

- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reloadFriends]; [AntForestManager.sharedInstance ensureFriendProfilesLoaded]; }
- (void)reloadFriends {
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.friendIds = portSortedFriendIdsForSelection(manager.waterFriendIds, YES);
    [self updateSearchResultsForSearchController:self.searchController];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = searchController.searchBar.text.lowercaseString;
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.filteredFriendIds = query.length ? [self.friendIds filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *uid, __unused NSDictionary *bindings) {
        NSString *name = [manager friendDisplayNameForUser:uid] ?: @"";
        return [name.lowercaseString containsString:query];
    }]] : self.friendIds;
    [self.tableView reloadData];
}
- (void)refreshFriends { [AntForestManager.sharedInstance refreshWaterFriends]; }
- (void)toggleWaterOnLaunch:(UISwitch *)sender { AntForestManager.sharedInstance.enableWaterOnLaunch = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableWaterOnLaunch"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"收取 · 打开蚂蚁森林自动浇水已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoWater:(UISwitch *)sender { AntForestManager *m = AntForestManager.sharedInstance; m.enableAutoWater = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoWater"]; if (sender.on) [m startScheduledWaterTimer]; else { [m.scheduledWaterTimer invalidate]; m.scheduledWaterTimer = nil; } }
- (void)changeAmount:(UISegmentedControl *)sender { AntForestManager.sharedInstance.waterEnergyId = 39 + sender.selectedSegmentIndex; [NSUserDefaults.standardUserDefaults setInteger:AntForestManager.sharedInstance.waterEnergyId forKey:@"waterEnergyId"]; }
- (void)toggleReminder:(UISwitch *)sender { AntForestManager.sharedInstance.waterReminderEnabled = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"waterReminderEnabled"]; }
- (void)showSchedule { [self.navigationController pushViewController:[[AntForestWaterSchedulePanel alloc] init] animated:YES]; }
- (void)confirmStart {
    AntForestManager *manager = AntForestManager.sharedInstance;
    NSUInteger count = manager.waterFriendIds.count; NSInteger grams = manager.waterGrams;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"确认开始浇水？" message:[NSString stringWithFormat:@"已选 %lu 位好友，按每人最多 3 次、每次 %ld g 计算，最多消耗 %ld g。", (unsigned long)count, (long)grams, (long)(count * 3 * grams)] preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"开始浇水" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) { [manager startWateringSelectedFriendsWithReason:@"手动浇水"]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.filteredFriendIds.count; }
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 46; }
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, 46)];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 7, header.bounds.size.width - 110, 32)]; title.autoresizingMask = UIViewAutoresizingFlexibleWidth; title.text = [NSString stringWithFormat:@"好友列表（已选 %lu 位）", (unsigned long)AntForestManager.sharedInstance.waterFriendIds.count]; title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; title.textColor = UIColor.secondaryLabelColor;
    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeSystem]; refresh.frame = CGRectMake(header.bounds.size.width - 84, 4, 68, 36); refresh.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin; [refresh setTitle:@"刷新" forState:UIControlStateNormal]; refresh.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; [refresh addTarget:self action:@selector(refreshFriends) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:title]; [header addSubview:refresh]; return header;
}
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 50; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"waterFriend"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"waterFriend"];
    NSString *uid = self.filteredFriendIds[indexPath.row];
    portConfigureFriendPickerCell(cell, uid, [AntForestManager.sharedInstance.waterFriendIds containsObject:uid]);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *uid = self.filteredFriendIds[indexPath.row]; NSMutableArray *selected = [AntForestManager.sharedInstance.waterFriendIds mutableCopy] ?: NSMutableArray.array; if ([selected containsObject:uid]) [selected removeObject:uid]; else [selected addObject:uid]; AntForestManager.sharedInstance.waterFriendIds = selected; [NSUserDefaults.standardUserDefaults setObject:selected forKey:@"waterFriendIds"]; [tableView deselectRowAtIndexPath:indexPath animated:YES]; [self.tableView reloadData];
}
@end

static void portInstallTableHeaderTip(UITableView *tableView, NSString *text) {
    UIView *tipWrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(tableView.bounds.size.width, 320), 60)];
    tipWrap.backgroundColor = UIColor.clearColor;
    UILabel *tip = [[UILabel alloc] init];
    tip.tag = 9901;
    tip.translatesAutoresizingMaskIntoConstraints = NO;
    tip.numberOfLines = 0;
    tip.lineBreakMode = NSLineBreakByWordWrapping;
    tip.font = [UIFont systemFontOfSize:12];
    tip.textColor = UIColor.secondaryLabelColor;
    tip.text = text;
    [tipWrap addSubview:tip];
    [NSLayoutConstraint activateConstraints:@[
        [tip.topAnchor constraintEqualToAnchor:tipWrap.topAnchor constant:10],
        [tip.leadingAnchor constraintEqualToAnchor:tipWrap.leadingAnchor constant:20],
        [tip.trailingAnchor constraintEqualToAnchor:tipWrap.trailingAnchor constant:-20],
        [tip.bottomAnchor constraintEqualToAnchor:tipWrap.bottomAnchor constant:-6],
    ]];
    tableView.tableHeaderView = tipWrap;
}

static void portLayoutTableHeaderTip(UITableView *tableView) {
    UIView *header = tableView.tableHeaderView;
    if (!header) return;
    CGFloat targetWidth = tableView.bounds.size.width;
    if (targetWidth <= 0) return;
    UILabel *tip = [header viewWithTag:9901];
    if ([tip isKindOfClass:UILabel.class]) {
        tip.preferredMaxLayoutWidth = MAX(100, targetWidth - 40);
    }
    CGSize fit = [header systemLayoutSizeFittingSize:CGSizeMake(targetWidth, UILayoutFittingCompressedSize.height)
                       withHorizontalFittingPriority:UILayoutPriorityRequired
                             verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat targetHeight = ceil(fit.height);
    if (fabs(header.frame.size.width - targetWidth) > 0.5 || fabs(header.frame.size.height - targetHeight) > 0.5) {
        header.frame = CGRectMake(0, 0, targetWidth, targetHeight);
        tableView.tableHeaderView = header;
    }
}

@implementation AntForestRainGrantPanel
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"能量雨赠送好友";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchResultsUpdater = self;
    self.searchController.searchBar.placeholder = @"搜索好友昵称";
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    
    portInstallTableHeaderTip(self.tableView, @"严格仅向下方勾选的好友赠送能量雨机会以获取第 2 场；若未勾选任何好友，则只自动收取自己的第 1 场，绝不误送。");
    
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadFriends) name:@"WaterFriendListUpdated" object:nil];
    [self reloadFriends];
    if (!self.friendIds.count) {
        [AntForestManager.sharedInstance refreshWaterFriends];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    portLayoutTableHeaderTip(self.tableView);
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reloadFriends]; [AntForestManager.sharedInstance ensureFriendProfilesLoaded]; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)reloadFriends {
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.friendIds = portSortedFriendIdsForSelection(manager.energyRainGrantFriends, NO);
    [self updateSearchResultsForSearchController:self.searchController];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = searchController.searchBar.text.lowercaseString;
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.filteredFriendIds = query.length ? [self.friendIds filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *uid, __unused NSDictionary *bindings) {
        NSString *name = [manager friendDisplayNameForUser:uid] ?: @"";
        return [name.lowercaseString containsString:query];
    }]] : self.friendIds;
    [self.tableView reloadData];
}
- (void)refreshFriends { [AntForestManager.sharedInstance refreshWaterFriends]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.filteredFriendIds.count; }
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 50; }
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 46; }
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, 46)];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 7, header.bounds.size.width - 110, 32)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.text = [NSString stringWithFormat:@"可赠送好友（已选 %lu 位）", (unsigned long)AntForestManager.sharedInstance.energyRainGrantFriends.count];
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.textColor = UIColor.secondaryLabelColor;
    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeSystem];
    refresh.frame = CGRectMake(header.bounds.size.width - 84, 4, 68, 36);
    refresh.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [refresh setTitle:@"刷新" forState:UIControlStateNormal];
    refresh.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [refresh addTarget:self action:@selector(refreshFriends) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:title]; [header addSubview:refresh];
    return header;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"rainGrantFriend"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"rainGrantFriend"];
    NSString *uid = self.filteredFriendIds[indexPath.row];
    portConfigureFriendPickerCell(cell, uid, [AntForestManager.sharedInstance.energyRainGrantFriends containsObject:uid]);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *uid = self.filteredFriendIds[indexPath.row];
    NSMutableArray *selected = [AntForestManager.sharedInstance.energyRainGrantFriends mutableCopy] ?: NSMutableArray.array;
    if ([selected containsObject:uid]) [selected removeObject:uid];
    else [selected addObject:uid];
    AntForestManager.sharedInstance.energyRainGrantFriends = selected;
    [NSUserDefaults.standardUserDefaults setObject:selected forKey:@"energyRainGrantFriends"];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.tableView reloadData];
}
@end

@implementation AntForestManorHirePanel
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"蚂蚁庄园雇佣好友";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchResultsUpdater = self;
    self.searchController.searchBar.placeholder = @"搜索好友昵称";
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    
    UIView *headerWrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width ?: 375, 148)];
    headerWrap.backgroundColor = UIColor.clearColor;
    
    UIView *card1 = [[UIView alloc] init];
    card1.backgroundColor = UIColor.systemBackgroundColor;
    card1.layer.cornerRadius = 16;
    card1.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *hireLabel = [[UILabel alloc] init];
    hireLabel.text = @"自动雇佣好友小鸡";
    hireLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    hireLabel.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *hireDetail = [[UILabel alloc] init];
    hireDetail.text = @"小鸡进食且空位未满时自动雇佣（消耗 50g 饲料/只）";
    hireDetail.font = [UIFont systemFontOfSize:12];
    hireDetail.textColor = UIColor.secondaryLabelColor;
    hireDetail.numberOfLines = 0;
    hireDetail.translatesAutoresizingMaskIntoConstraints = NO;
    
    UISwitch *hireSwitch = [[UISwitch alloc] init];
    hireSwitch.on = AntForestManager.sharedInstance.enableManorHire;
    [hireSwitch addTarget:self action:@selector(toggleEnableManorHire:) forControlEvents:UIControlEventValueChanged];
    hireSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    
    [card1 addSubview:hireLabel];
    [card1 addSubview:hireDetail];
    [card1 addSubview:hireSwitch];
    
    UILabel *tipLabel = [[UILabel alloc] init];
    tipLabel.tag = 9001;
    tipLabel.text = @"开启后支持勾选多位好友作为备选池（最多同时雇 2 只）：将按勾选顺序依次顺延补满空位，被召回后自动补雇；全部不选则自动从庄园好友榜雇佣。";
    tipLabel.font = [UIFont systemFontOfSize:12];
    tipLabel.textColor = UIColor.secondaryLabelColor;
    tipLabel.numberOfLines = 0;
    tipLabel.lineBreakMode = NSLineBreakByWordWrapping;
    tipLabel.translatesAutoresizingMaskIntoConstraints = NO;
    
    [headerWrap addSubview:card1];
    [headerWrap addSubview:tipLabel];
    
    [NSLayoutConstraint activateConstraints:@[
        [card1.topAnchor constraintEqualToAnchor:headerWrap.topAnchor constant:10],
        [card1.leadingAnchor constraintEqualToAnchor:headerWrap.leadingAnchor constant:16],
        [card1.trailingAnchor constraintEqualToAnchor:headerWrap.trailingAnchor constant:-16],
        
        [hireSwitch.centerYAnchor constraintEqualToAnchor:card1.centerYAnchor],
        [hireSwitch.trailingAnchor constraintEqualToAnchor:card1.trailingAnchor constant:-16],
        
        [hireLabel.topAnchor constraintEqualToAnchor:card1.topAnchor constant:12],
        [hireLabel.leadingAnchor constraintEqualToAnchor:card1.leadingAnchor constant:16],
        [hireLabel.trailingAnchor constraintLessThanOrEqualToAnchor:hireSwitch.leadingAnchor constant:-12],
        
        [hireDetail.topAnchor constraintEqualToAnchor:hireLabel.bottomAnchor constant:3],
        [hireDetail.leadingAnchor constraintEqualToAnchor:hireLabel.leadingAnchor],
        [hireDetail.trailingAnchor constraintLessThanOrEqualToAnchor:hireSwitch.leadingAnchor constant:-12],
        [hireDetail.bottomAnchor constraintEqualToAnchor:card1.bottomAnchor constant:-12],
        
        [tipLabel.topAnchor constraintEqualToAnchor:card1.bottomAnchor constant:10],
        [tipLabel.leadingAnchor constraintEqualToAnchor:headerWrap.leadingAnchor constant:20],
        [tipLabel.trailingAnchor constraintEqualToAnchor:headerWrap.trailingAnchor constant:-20],
        [tipLabel.bottomAnchor constraintEqualToAnchor:headerWrap.bottomAnchor constant:-6],
    ]];
    self.tableView.tableHeaderView = headerWrap;
    
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadFriends) name:@"WaterFriendListUpdated" object:nil];
    [self reloadFriends];
    if (!self.friendIds.count) {
        [AntForestManager.sharedInstance refreshWaterFriends];
    }
}
- (void)toggleEnableManorHire:(UISwitch *)sender {
    AntForestManager.sharedInstance.enableManorHire = sender.on;
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableManorHire"];
    [AntForestManager.sharedInstance recordStage:sender.on ? @"蚂蚁庄园：已开启自动雇佣好友小鸡" : @"蚂蚁庄园：已关闭自动雇佣好友小鸡"];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (header && width > 40) {
        UILabel *tipLabel = [header viewWithTag:9001];
        if ([tipLabel isKindOfClass:UILabel.class]) {
            tipLabel.preferredMaxLayoutWidth = width - 40;
        }
        CGSize fit = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGFloat targetH = ceil(fit.height);
        if (fabs(header.frame.size.width - width) > 0.5 || fabs(header.frame.size.height - targetH) > 0.5) {
            header.frame = CGRectMake(0, 0, width, targetH);
            self.tableView.tableHeaderView = header;
        }
    }
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reloadFriends]; [AntForestManager.sharedInstance ensureFriendProfilesLoaded]; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)reloadFriends {
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.friendIds = portSortedFriendIdsForSelection(manager.manorHireFriendIds, NO);
    [self updateSearchResultsForSearchController:self.searchController];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = searchController.searchBar.text.lowercaseString;
    AntForestManager *manager = AntForestManager.sharedInstance;
    self.filteredFriendIds = query.length ? [self.friendIds filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *uid, __unused NSDictionary *bindings) {
        NSString *name = [manager friendDisplayNameForUser:uid] ?: @"";
        return [name.lowercaseString containsString:query];
    }]] : self.friendIds;
    [self.tableView reloadData];
}
- (void)refreshFriends { [AntForestManager.sharedInstance refreshWaterFriends]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.filteredFriendIds.count; }
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 50; }
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 46; }
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, 46)];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 7, header.bounds.size.width - 110, 32)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.text = [NSString stringWithFormat:@"可雇佣好友（已选 %lu 位）", (unsigned long)AntForestManager.sharedInstance.manorHireFriendIds.count];
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.textColor = UIColor.secondaryLabelColor;
    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeSystem];
    refresh.frame = CGRectMake(header.bounds.size.width - 84, 4, 68, 36);
    refresh.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [refresh setTitle:@"刷新" forState:UIControlStateNormal];
    refresh.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [refresh addTarget:self action:@selector(refreshFriends) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:title]; [header addSubview:refresh];
    return header;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manorHireFriend"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"manorHireFriend"];
    NSString *uid = self.filteredFriendIds[indexPath.row];
    portConfigureFriendPickerCell(cell, uid, [AntForestManager.sharedInstance.manorHireFriendIds containsObject:uid]);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *uid = self.filteredFriendIds[indexPath.row];
    NSMutableArray *selected = [AntForestManager.sharedInstance.manorHireFriendIds mutableCopy] ?: NSMutableArray.array;
    if ([selected containsObject:uid]) [selected removeObject:uid];
    else [selected addObject:uid];
    AntForestManager.sharedInstance.manorHireFriendIds = selected;
    [NSUserDefaults.standardUserDefaults setObject:selected forKey:@"manorHireFriendIds"];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.tableView reloadData];
}
@end

@implementation AntForestStepSimulatorPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"步数模拟设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    AFStepSimulator *simulator = AFStepSimulator.shared;
    [simulator installAvailableHooks];
    
    UIView *card = [[UIView alloc] init]; card.backgroundColor = UIColor.systemBackgroundColor; card.layer.cornerRadius = 16; card.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *enabledTitle = [[UILabel alloc] init]; enabledTitle.text = @"启用步数模拟"; enabledTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; enabledTitle.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *enabledDetail = [[UILabel alloc] init]; enabledDetail.text = @"关闭后立即恢复支付宝读取到的真实步数"; enabledDetail.font = [UIFont systemFontOfSize:12]; enabledDetail.textColor = UIColor.secondaryLabelColor; enabledDetail.translatesAutoresizingMaskIntoConstraints = NO;
    self.enabledSwitch = [[UISwitch alloc] init]; self.enabledSwitch.on = simulator.enabled; self.enabledSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    [self.enabledSwitch addTarget:self action:@selector(toggleEnabled:) forControlEvents:UIControlEventValueChanged];
    
    UIView *rangeCard = [[UIView alloc] init]; rangeCard.backgroundColor = UIColor.systemBackgroundColor; rangeCard.layer.cornerRadius = 16; rangeCard.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *rangeTitle = [[UILabel alloc] init]; rangeTitle.text = @"步数范围"; rangeTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; rangeTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.minField = [self numberFieldWithText:[NSString stringWithFormat:@"%ld", (long)simulator.minStep] placeholder:@"最小值"];
    self.maxField = [self numberFieldWithText:[NSString stringWithFormat:@"%ld", (long)simulator.maxStep] placeholder:@"最大值"];
    UILabel *separator = [[UILabel alloc] init]; separator.text = @"至"; separator.textColor = UIColor.secondaryLabelColor; separator.font = [UIFont systemFontOfSize:14]; separator.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *range = [[UIStackView alloc] initWithArrangedSubviews:@[self.minField, separator, self.maxField]]; range.axis = UILayoutConstraintAxisHorizontal; range.spacing = 10; range.alignment = UIStackViewAlignmentCenter; range.translatesAutoresizingMaskIntoConstraints = NO;
    [self.minField.widthAnchor constraintEqualToConstant:112].active = YES; [self.maxField.widthAnchor constraintEqualToConstant:112].active = YES;
    
    UIView *rangeDiv = [[UIView alloc] init]; rangeDiv.backgroundColor = UIColor.systemGray5Color; rangeDiv.translatesAutoresizingMaskIntoConstraints = NO;
    
    UILabel *modeTitle = [[UILabel alloc] init]; modeTitle.text = @"生成方式"; modeTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; modeTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.modeControl = [[UISegmentedControl alloc] initWithItems:@[@"日稳定", @"每次随机"]]; self.modeControl.selectedSegmentIndex = simulator.mode; self.modeControl.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *hint = [[UILabel alloc] init]; hint.text = @"日稳定：同一天读数一致；每次随机：每次读取实时变动。"; hint.font = [UIFont systemFontOfSize:12]; hint.textColor = UIColor.secondaryLabelColor; hint.numberOfLines = 0; hint.translatesAutoresizingMaskIntoConstraints = NO;
    
    UIView *modeDiv = [[UIView alloc] init]; modeDiv.backgroundColor = UIColor.systemGray5Color; modeDiv.translatesAutoresizingMaskIntoConstraints = NO;
    
    self.statusLabel = [[UILabel alloc] init]; self.statusLabel.font = [UIFont systemFontOfSize:12]; self.statusLabel.textColor = UIColor.secondaryLabelColor; self.statusLabel.numberOfLines = 0; self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self refreshStatus];
    
    UIButton *save = [UIButton buttonWithType:UIButtonTypeSystem];
    [save setTitle:@"保存设置" forState:UIControlStateNormal];
    save.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    save.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    [save setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    save.layer.cornerRadius = 14;
    save.layer.masksToBounds = YES;
    [save addTarget:self action:@selector(save) forControlEvents:UIControlEventTouchUpInside];
    save.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self.view addSubview:card]; [self.view addSubview:rangeCard]; [card addSubview:enabledTitle]; [card addSubview:enabledDetail]; [card addSubview:self.enabledSwitch];
    [rangeCard addSubview:rangeTitle]; [rangeCard addSubview:range];
    [rangeCard addSubview:rangeDiv];
    [rangeCard addSubview:modeTitle]; [rangeCard addSubview:self.modeControl]; [rangeCard addSubview:hint];
    [rangeCard addSubview:modeDiv];
    [rangeCard addSubview:self.statusLabel]; [self.view addSubview:save];
    
    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16], [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16], [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16], [card.heightAnchor constraintEqualToConstant:70],
        [enabledTitle.topAnchor constraintEqualToAnchor:card.topAnchor constant:14], [enabledTitle.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16], [enabledDetail.topAnchor constraintEqualToAnchor:enabledTitle.bottomAnchor constant:4], [enabledDetail.leadingAnchor constraintEqualToAnchor:enabledTitle.leadingAnchor], [self.enabledSwitch.centerYAnchor constraintEqualToAnchor:card.centerYAnchor], [self.enabledSwitch.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        
        [rangeCard.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:12], [rangeCard.leadingAnchor constraintEqualToAnchor:card.leadingAnchor], [rangeCard.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [rangeTitle.topAnchor constraintEqualToAnchor:rangeCard.topAnchor constant:14], [rangeTitle.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [range.topAnchor constraintEqualToAnchor:rangeTitle.bottomAnchor constant:10], [range.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16],
        
        [rangeDiv.topAnchor constraintEqualToAnchor:range.bottomAnchor constant:14], [rangeDiv.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [rangeDiv.trailingAnchor constraintEqualToAnchor:rangeCard.trailingAnchor constant:-16], [rangeDiv.heightAnchor constraintEqualToConstant:1],
        
        [modeTitle.topAnchor constraintEqualToAnchor:rangeDiv.bottomAnchor constant:14], [modeTitle.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16],
        [self.modeControl.topAnchor constraintEqualToAnchor:modeTitle.bottomAnchor constant:10], [self.modeControl.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [self.modeControl.trailingAnchor constraintEqualToAnchor:rangeCard.trailingAnchor constant:-16],
        [hint.topAnchor constraintEqualToAnchor:self.modeControl.bottomAnchor constant:8], [hint.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [hint.trailingAnchor constraintEqualToAnchor:rangeCard.trailingAnchor constant:-16],
        
        [modeDiv.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:12], [modeDiv.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [modeDiv.trailingAnchor constraintEqualToAnchor:rangeCard.trailingAnchor constant:-16], [modeDiv.heightAnchor constraintEqualToConstant:1],
        
        [self.statusLabel.topAnchor constraintEqualToAnchor:modeDiv.bottomAnchor constant:10], [self.statusLabel.leadingAnchor constraintEqualToAnchor:rangeCard.leadingAnchor constant:16], [self.statusLabel.trailingAnchor constraintEqualToAnchor:rangeCard.trailingAnchor constant:-16], [self.statusLabel.bottomAnchor constraintEqualToAnchor:rangeCard.bottomAnchor constant:-14],
        
        [save.topAnchor constraintEqualToAnchor:rangeCard.bottomAnchor constant:24], [save.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20], [save.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20], [save.heightAnchor constraintEqualToConstant:48],
    ]];
}

- (UITextField *)numberFieldWithText:(NSString *)text placeholder:(NSString *)placeholder {
    UITextField *field = [[UITextField alloc] init]; field.text = text; field.placeholder = placeholder; field.keyboardType = UIKeyboardTypeNumberPad; field.textAlignment = NSTextAlignmentCenter; field.borderStyle = UITextBorderStyleRoundedRect; field.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightMedium]; field.translatesAutoresizingMaskIntoConstraints = NO; return field;
}

- (void)refreshStatus { self.statusLabel.text = [NSString stringWithFormat:@"Hook 状态：%@", AFStepSimulator.shared.hookStatusText]; }
- (void)close { [self.navigationController popViewControllerAnimated:YES]; }
- (void)toggleEnabled:(UISwitch *)sender {
    AFStepSimulator *simulator = AFStepSimulator.shared;
    [simulator updateEnabled:sender.on minStep:simulator.minStep maxStep:simulator.maxStep mode:simulator.mode];
    [self refreshStatus];
}
- (void)save {
    NSInteger minStep = self.minField.text.integerValue;
    NSInteger maxStep = self.maxField.text.integerValue;
    if (minStep < 1 || maxStep < minStep || maxStep > 1000000) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"范围无效" message:@"请输入 1 至 1,000,000 之间、且最大值不小于最小值的步数范围。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    AFStepSimulator *simulator = AFStepSimulator.shared;
    [simulator updateEnabled:simulator.enabled minStep:minStep maxStep:maxStep mode:(AFStepSimulatorMode)self.modeControl.selectedSegmentIndex];
    [self refreshStatus];
    UIAlertController *okAlert = [UIAlertController alertControllerWithTitle:@"保存成功" message:@"步数模拟配置已生效" preferredStyle:UIAlertControllerStyleAlert];
    [okAlert addAction:[UIAlertAction actionWithTitle:@"好的" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:okAlert animated:YES completion:nil];
}

@end

@implementation AntForestChangelogPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"更新日志";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    }

    UIScrollView *scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:scrollView];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:stack];

    // 顶部版本卡片
    UIView *headerCard = [[UIView alloc] init];
    headerCard.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:0.09];
    headerCard.layer.cornerRadius = 16;
    headerCard.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *badgeIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"sparkles"]];
    badgeIcon.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    badgeIcon.contentMode = UIViewContentModeScaleAspectFit;
    badgeIcon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *verTitle = [[UILabel alloc] init];
    verTitle.text = @"AntForestPort v3.3.3";
    verTitle.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    verTitle.textColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    verTitle.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *verSub = [[UILabel alloc] init];
    verSub.text = @"正式版 · 本版详细更新说明";
    verSub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    verSub.textColor = UIColor.secondaryLabelColor;
    verSub.translatesAutoresizingMaskIntoConstraints = NO;

    [headerCard addSubview:badgeIcon];
    [headerCard addSubview:verTitle];
    [headerCard addSubview:verSub];
    [NSLayoutConstraint activateConstraints:@[
        [badgeIcon.leadingAnchor constraintEqualToAnchor:headerCard.leadingAnchor constant:16],
        [badgeIcon.centerYAnchor constraintEqualToAnchor:headerCard.centerYAnchor],
        [badgeIcon.widthAnchor constraintEqualToConstant:26],
        [badgeIcon.heightAnchor constraintEqualToConstant:26],
        [verTitle.topAnchor constraintEqualToAnchor:headerCard.topAnchor constant:14],
        [verTitle.leadingAnchor constraintEqualToAnchor:badgeIcon.trailingAnchor constant:12],
        [verTitle.trailingAnchor constraintEqualToAnchor:headerCard.trailingAnchor constant:-16],
        [verSub.topAnchor constraintEqualToAnchor:verTitle.bottomAnchor constant:3],
        [verSub.leadingAnchor constraintEqualToAnchor:verTitle.leadingAnchor],
        [verSub.trailingAnchor constraintEqualToAnchor:verTitle.trailingAnchor],
        [verSub.bottomAnchor constraintEqualToAnchor:headerCard.bottomAnchor constant:-14],
    ]];
    [stack addArrangedSubview:headerCard];

    NSArray<NSDictionary *> *sections = @[
        @{
            @"title": @"核心修复（蚂蚁庄园与开关解耦）",
            @"icon": @"wrench.and.screwdriver.fill",
            @"items": @[
                @"【收取好友能量独立解耦】原「自动收取」更名为「收取好友能量」；关闭后仅停止扫描与收取好友能量，「收取自己能量」及所有已开启的子模块任务（庄园、海洋、领奖励、芭芭农场、金豆夺宝、AI摸鱼、神奇物种、保护地等）均照常后台运行。",
                @"【停留森林页全自动喂食与雇佣】修复停留在蚂蚁森林首页时不自动喂小鸡、不自动雇佣好友的问题：放行带 lotteryPlusInfo 的庄园回包、隔离森林报错防止误封庄园、改为封顶式智能进食休眠并补齐森林页投喂/雇佣/同步回包识别与离屏 Bridge 自愈。",
                @"【小鸡睡觉防无限投喂】修复蚂蚁庄园小鸡夜间睡觉且食盆有余粮时循环投喂的问题，新增睡觉/余粮保护及服务端拒收自动退避 15 分钟机制。"
            ]
        },
        @{
            @"title": @"任务链路专项修复",
            @"icon": @"sparkles",
            @"items": @[
                @"【每日能量签到与阶梯大奖】修复每次进森林重复误报已签到，以及能量签到未真实执行导致累计阶梯奖励（+40g/+60g/+100g）未激活的问题，严格以真实签到状态核验并优先完成签到。",
                @"【森林寻宝消耗活力值得机会】修复芭芭农场抽抽乐串线截胡森林寻宝回包及 activityId 竞态问题，恢复稳定自动完成「消耗活力值得机会 (0/2)」。",
                @"【AI摸鱼次数跑满】修复 AI 摸鱼主页回包被芭芭农场误截胡导致剩余摸鱼次数未做完的问题，提升单轮连摸上限并完善解救小鱼与自动续摸闭环。"
            ]
        },
        @{
            @"title": @"扫描稳定性优化",
            @"icon": @"checkmark.shield.fill",
            @"items": @[
                @"【活性看门狗与完整错峰】修复均衡/安全档扫描 50+ 好友超过 90 秒时被硬看门狗拦腰截断（误报“任务已停止或桥接不可用”）的问题，改为仅在真实停滞时释放锁，并等待整轮扫描完整结束后再错峰调度后续模块。",
                @"【状态日志更透明】庄园进食日志新增“在院 X/3 只”显示，并补齐风控冷却与后台同步超时轻量提示，便于随时掌握运行状态。"
            ]
        }
    ];

    for (NSDictionary *sec in sections) {
        [stack addArrangedSubview:[self buildSectionCardWithTitle:sec[@"title"] icon:sec[@"icon"] items:sec[@"items"]]];
    }

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor constant:14],
        [stack.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor constant:-32],
    ]];
}

- (UIView *)buildSectionCardWithTitle:(NSString *)title icon:(NSString *)iconName items:(NSArray<NSString *> *)items {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = UIColor.systemBackgroundColor;
    card.layer.cornerRadius = 16;
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:iconName]];
    iconView.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *divider = [[UIView alloc] init];
    divider.backgroundColor = UIColor.separatorColor;
    divider.alpha = 0.35;
    divider.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *listStack = [[UIStackView alloc] init];
    listStack.axis = UILayoutConstraintAxisVertical;
    listStack.spacing = 10;
    listStack.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSString *text in items) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentTop;
        row.spacing = 8;

        UILabel *dot = [[UILabel alloc] init];
        dot.text = @"•";
        dot.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
        dot.textColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
        [dot setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UILabel *itemLabel = [[UILabel alloc] init];
        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.lineSpacing = 3;
        itemLabel.attributedText = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:13.5],
            NSForegroundColorAttributeName: UIColor.labelColor,
            NSParagraphStyleAttributeName: ps
        }];
        itemLabel.numberOfLines = 0;

        [row addArrangedSubview:dot];
        [row addArrangedSubview:itemLabel];
        [listStack addArrangedSubview:row];
    }

    [card addSubview:iconView];
    [card addSubview:titleLabel];
    [card addSubview:divider];
    [card addSubview:listStack];

    [NSLayoutConstraint activateConstraints:@[
        [iconView.topAnchor constraintEqualToAnchor:card.topAnchor constant:15],
        [iconView.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconView.widthAnchor constraintEqualToConstant:19],
        [iconView.heightAnchor constraintEqualToConstant:19],
        [titleLabel.centerYAnchor constraintEqualToAnchor:iconView.centerYAnchor],
        [titleLabel.leadingAnchor constraintEqualToAnchor:iconView.trailingAnchor constant:8],
        [titleLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [divider.topAnchor constraintEqualToAnchor:iconView.bottomAnchor constant:12],
        [divider.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [divider.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [divider.heightAnchor constraintEqualToConstant:0.5],
        [listStack.topAnchor constraintEqualToAnchor:divider.bottomAnchor constant:12],
        [listStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [listStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [listStack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
    ]];
    return card;
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

@implementation AntForestSettingsPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"功能设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"返回" style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"更新日志" style:UIBarButtonItemStylePlain target:self action:@selector(showChangelog)];
    
    UIScrollView *scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:scrollView];
    
    UIView *contentView = [[UIView alloc] init];
    contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:contentView];
    
    UIView *quietTipCard = [[UIView alloc] init];
    quietTipCard.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:0.08];
    quietTipCard.layer.cornerRadius = 14;
    quietTipCard.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *quietIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"clock.fill"]];
    quietIcon.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    quietIcon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *quietLabel = [[UILabel alloc] init];
    quietLabel.text = @"能量优先静默期提醒：每日 00:00~00:30、07:00~07:30 暂停所有日常任务，全力优先收取能量；其余时段按设定时刻自动执行。";
    quietLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    quietLabel.textColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    quietLabel.numberOfLines = 0;
    quietLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [quietTipCard addSubview:quietIcon];
    [quietTipCard addSubview:quietLabel];
    [NSLayoutConstraint activateConstraints:@[
        [quietIcon.leadingAnchor constraintEqualToAnchor:quietTipCard.leadingAnchor constant:14],
        [quietIcon.centerYAnchor constraintEqualToAnchor:quietTipCard.centerYAnchor],
        [quietIcon.widthAnchor constraintEqualToConstant:18],
        [quietIcon.heightAnchor constraintEqualToConstant:18],
        [quietLabel.topAnchor constraintEqualToAnchor:quietTipCard.topAnchor constant:10],
        [quietLabel.bottomAnchor constraintEqualToAnchor:quietTipCard.bottomAnchor constant:-10],
        [quietLabel.leadingAnchor constraintEqualToAnchor:quietIcon.trailingAnchor constant:10],
        [quietLabel.trailingAnchor constraintEqualToAnchor:quietTipCard.trailingAnchor constant:-14],
    ]];
    
    UIView *speedCard = [[UIView alloc] init];
    speedCard.backgroundColor = UIColor.systemBackgroundColor;
    speedCard.layer.cornerRadius = 16;
    speedCard.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *speedIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"speedometer"]];
    speedIcon.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    speedIcon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *speedTitle = [[UILabel alloc] init];
    speedTitle.text = @"收取节奏档位";
    speedTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    speedTitle.textColor = UIColor.labelColor;
    speedTitle.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *speedDetail = [[UILabel alloc] init];
    NSInteger curSpeedMode = AntForestManager.sharedInstance.collectSpeedMode;
    if (curSpeedMode < 0 || curSpeedMode > 2) curSpeedMode = 0;
    speedDetail.text = (curSpeedMode == 2)
        ? @"极快速度抢收，容易触发蚂蚁森林封控（自担风险）"
        : ((curSpeedMode == 1)
            ? @"速度稍快一些，收能量更省时"
            : @"慢速模拟真人，更不容易被限制（推荐）");
    speedDetail.font = [UIFont systemFontOfSize:11];
    speedDetail.textColor = (curSpeedMode == 2) ? UIColor.systemOrangeColor : UIColor.secondaryLabelColor;
    speedDetail.numberOfLines = 2;
    speedDetail.adjustsFontSizeToFitWidth = YES;
    speedDetail.minimumScaleFactor = 0.75;
    speedDetail.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedModeDetailLabel = speedDetail;
    UISegmentedControl *speedControl = [[UISegmentedControl alloc] initWithItems:@[@"安全", @"均衡", @"极速"]];
    speedControl.selectedSegmentIndex = curSpeedMode;
    [speedControl addTarget:self action:@selector(changeCollectSpeedMode:) forControlEvents:UIControlEventValueChanged];
    speedControl.translatesAutoresizingMaskIntoConstraints = NO;
    [speedCard addSubview:speedIcon];
    [speedCard addSubview:speedTitle];
    [speedCard addSubview:speedDetail];
    [speedCard addSubview:speedControl];
    [NSLayoutConstraint activateConstraints:@[
        [speedIcon.leadingAnchor constraintEqualToAnchor:speedCard.leadingAnchor constant:18],
        [speedIcon.centerYAnchor constraintEqualToAnchor:speedCard.centerYAnchor],
        [speedIcon.widthAnchor constraintEqualToConstant:22],
        [speedIcon.heightAnchor constraintEqualToConstant:22],
        [speedControl.trailingAnchor constraintEqualToAnchor:speedCard.trailingAnchor constant:-14],
        [speedControl.centerYAnchor constraintEqualToAnchor:speedCard.centerYAnchor],
        [speedControl.widthAnchor constraintEqualToConstant:136],
        [speedTitle.topAnchor constraintEqualToAnchor:speedCard.topAnchor constant:12],
        [speedTitle.leadingAnchor constraintEqualToAnchor:speedIcon.trailingAnchor constant:12],
        [speedTitle.trailingAnchor constraintLessThanOrEqualToAnchor:speedControl.leadingAnchor constant:-10],
        [speedDetail.topAnchor constraintEqualToAnchor:speedTitle.bottomAnchor constant:3],
        [speedDetail.leadingAnchor constraintEqualToAnchor:speedTitle.leadingAnchor],
        [speedDetail.trailingAnchor constraintLessThanOrEqualToAnchor:speedControl.leadingAnchor constant:-10],
    ]];
    
    UIButton *riskCooldown = [self settingsButtonWithTitle:@"风控保护冷却" detail:[AntForestManager.sharedInstance forestRiskCooldownStatusText] icon:@"checkmark.shield.fill" action:@selector(handleRiskCooldownTap)];
    self.riskCooldownButton = riskCooldown;
    [self updateRiskCooldownButtonAppearance];
    
    UIButton *schedule = [self settingsButtonWithTitle:@"定时收取设置" detail:@"管理每日固定收取时刻" icon:@"calendar" action:@selector(showSchedule)];
    UIButton *step = [self settingsButtonWithTitle:@"步数模拟设置" detail:@"独立配置支付宝可见步数" icon:@"figure.walk" action:@selector(showStepSimulator)];
    UIButton *water = [self settingsButtonWithTitle:@"好友浇水设置" detail:@"选择好友、克数与定时任务" icon:@"drop.fill" action:@selector(showWater)];
    NSUInteger rainGrantCount = AntForestManager.sharedInstance.energyRainGrantFriends.count;
    NSString *rainGrantDetail = [NSString stringWithFormat:@"已选 %lu 位好友；森林首页后台满分收能量雨，仅向已选好友赠送以获第 2 场（未选不送）", (unsigned long)rainGrantCount];
    UIButton *rainGrant = [self settingsButtonWithTitle:@"能量雨赠送好友" detail:rainGrantDetail icon:@"cloud.rain.fill" action:@selector(showRainGrant)];
    self.rainGrantButton = rainGrant;
    UIButton *revive = [self settingsButtonWithTitle:@"自动复活好友过期能量" detail:@"森林首页后台自动复活好友过期能量（每日最多 6 位）" icon:@"heart.circle.fill" action:nil];
    UISwitch *reviveSwitch = [[UISwitch alloc] init]; reviveSwitch.on = AntForestManager.sharedInstance.enableAutoRevive; reviveSwitch.translatesAutoresizingMaskIntoConstraints = NO; [reviveSwitch addTarget:self action:@selector(toggleAutoRevive:) forControlEvents:UIControlEventValueChanged]; [revive addSubview:reviveSwitch];
    UIButton *earn = [self settingsButtonWithTitle:@"赚能量（打地鼠玩法）" detail:@"森林首页后台自动 6 秒拼手速打地鼠（兼容模式），进活动页时继续辅助点击" icon:@"hand.tap.fill" action:nil];
    UISwitch *earnSwitch = [[UISwitch alloc] init]; earnSwitch.on = AntForestManager.sharedInstance.enableAutoEarn; earnSwitch.translatesAutoresizingMaskIntoConstraints = NO; [earnSwitch addTarget:self action:@selector(toggleAutoEarn:) forControlEvents:UIControlEventValueChanged]; [earn addSubview:earnSwitch];
    UIButton *ocean = [self settingsButtonWithTitle:@"神奇海洋（清理与迎回）" detail:@"森林首页后台自动清理自己与好友海域、收集拼图并欢迎伙伴回家" icon:@"sparkles" action:nil];
    UISwitch *oceanSwitch = [[UISwitch alloc] init]; oceanSwitch.on = AntForestManager.sharedInstance.enableCleanOcean; oceanSwitch.translatesAutoresizingMaskIntoConstraints = NO; [oceanSwitch addTarget:self action:@selector(toggleCleanOcean:) forControlEvents:UIControlEventValueChanged]; [ocean addSubview:oceanSwitch];
    UIButton *oceanTasks = [self settingsButtonWithTitle:@"神奇海洋（任务与答题）" detail:@"森林首页后台自动完成海洋日常任务、每日答题与拼图领奖" icon:@"sparkles.rectangle.stack.fill" action:nil];
    UISwitch *oceanTasksSwitch = [[UISwitch alloc] init]; oceanTasksSwitch.on = AntForestManager.sharedInstance.enableAutoOceanTasks; oceanTasksSwitch.translatesAutoresizingMaskIntoConstraints = NO; [oceanTasksSwitch addTarget:self action:@selector(toggleAutoOceanTasks:) forControlEvents:UIControlEventValueChanged]; [oceanTasks addSubview:oceanTasksSwitch];
    NSString *currentRewardStartTime = AntForestManager.sharedInstance.rewardTaskStartTime ?: @"07:00";
    NSString *rewardDetail = [NSString stringWithFormat:@"每日 %@ 开启（点击改时刻）；森林首页后台自动签到、领奖励/阶梯奖、寻宝与绿洲乐园任务/开宝箱", currentRewardStartTime];
    UIButton *reward = [self settingsButtonWithTitle:@"领奖励 & 森林寻宝 & 绿洲乐园" detail:rewardDetail icon:@"gift.fill" action:@selector(showRewardTimePicker)];
    self.rewardButton = reward;
    UISwitch *rewardSwitch = [[UISwitch alloc] init]; rewardSwitch.on = AntForestManager.sharedInstance.enableAutoRewardTasks; rewardSwitch.translatesAutoresizingMaskIntoConstraints = NO; [rewardSwitch addTarget:self action:@selector(toggleAutoRewardTasks:) forControlEvents:UIControlEventValueChanged]; [reward addSubview:rewardSwitch];
    
    UIButton *aiFish = [self settingsButtonWithTitle:@"AI摸鱼（任务与自动摸鱼）" detail:@"森林首页后台自动完成摸鱼任务、连摸领能量、救鱼与心动小鱼点赞赚能量" icon:@"fish.fill" action:nil];
    UISwitch *aiFishSwitch = [[UISwitch alloc] init]; aiFishSwitch.on = AntForestManager.sharedInstance.enableAutoAIFish; aiFishSwitch.translatesAutoresizingMaskIntoConstraints = NO; [aiFishSwitch addTarget:self action:@selector(toggleAutoAIFish:) forControlEvents:UIControlEventValueChanged]; [aiFish addSubview:aiFishSwitch];
    
    UIButton *dodoTasks = [self settingsButtonWithTitle:@"神奇物种（任务与抽卡）" detail:@"森林首页后台自动每日免费抽卡（平日1次/周末2次）、V2刮刮卡领能量并完成物种任务领奖" icon:@"pawprint.fill" action:nil];
    UISwitch *dodoTasksSwitch = [[UISwitch alloc] init]; dodoTasksSwitch.on = AntForestManager.sharedInstance.enableAutoDodoTasks; dodoTasksSwitch.translatesAutoresizingMaskIntoConstraints = NO; [dodoTasksSwitch addTarget:self action:@selector(toggleAutoDodoTasks:) forControlEvents:UIControlEventValueChanged]; [dodoTasks addSubview:dodoTasksSwitch];
    
    UIButton *farmTasks = [self settingsButtonWithTitle:@"芭芭农场（做任务集肥料）" detail:@"森林首页后台自动签到、领小鸡肥与做部分浏览/抽奖任务（进农场可补做更多）" icon:@"leaf.circle.fill" action:nil];
    UISwitch *farmTasksSwitch = [[UISwitch alloc] init]; farmTasksSwitch.on = AntForestManager.sharedInstance.enableAutoFarmTasks; farmTasksSwitch.translatesAutoresizingMaskIntoConstraints = NO; [farmTasksSwitch addTarget:self action:@selector(toggleAutoFarmTasks:) forControlEvents:UIControlEventValueChanged]; [farmTasks addSubview:farmTasksSwitch];
    
    UIButton *goldenBean = [self settingsButtonWithTitle:@"金豆夺宝（攒豆联动抽抽乐）" detail:@"零消耗自动签到、求签、收浮豆、做金豆任务、金猫矿工挖矿与砸蛋，联动领农场抽抽乐机会（不消耗肥料换豆）" icon:@"sparkles" action:nil];
    UISwitch *goldenBeanSwitch = [[UISwitch alloc] init]; goldenBeanSwitch.on = AntForestManager.sharedInstance.enableAutoGoldenBean; goldenBeanSwitch.translatesAutoresizingMaskIntoConstraints = NO; [goldenBeanSwitch addTarget:self action:@selector(toggleAutoGoldenBean:) forControlEvents:UIControlEventValueChanged]; [goldenBean addSubview:goldenBeanSwitch];
    
    UIButton *manorTasks = [self settingsButtonWithTitle:@"蚂蚁庄园" detail:@"随后台循环持续监控喂食、召回、驱赶、补雇与收蛋/收肥，活跃期自动签到/答题/厨房/抽抽乐任务/领饲料" icon:@"oval.portrait.fill" action:nil];
    UISwitch *manorTasksSwitch = [[UISwitch alloc] init]; manorTasksSwitch.on = AntForestManager.sharedInstance.enableAutoManor; manorTasksSwitch.translatesAutoresizingMaskIntoConstraints = NO; [manorTasksSwitch addTarget:self action:@selector(toggleAutoManor:) forControlEvents:UIControlEventValueChanged]; [manorTasks addSubview:manorTasksSwitch];
    
    BOOL manorHireEnabled = AntForestManager.sharedInstance.enableManorHire;
    NSUInteger manorHireCount = AntForestManager.sharedInstance.manorHireFriendIds.count;
    NSString *manorHireDetail = !manorHireEnabled
        ? @"已关闭；点击进入可开启自动雇佣并指定好友小鸡打工"
        : (manorHireCount > 0
            ? [NSString stringWithFormat:@"已开启（已选 %lu 位好友）；按顺序顺延补满 2 个打工位，被召回自动补雇", (unsigned long)manorHireCount]
            : @"已开启（自动好友榜）；未指定好友时从庄园好友榜自动雇佣");
    UIButton *manorHire = [self settingsButtonWithTitle:@"蚂蚁庄园雇佣好友" detail:manorHireDetail icon:@"person.2.fill" action:@selector(showManorHire)];
    self.manorHireButton = manorHire;
    
    UIButton *patrolNew = [self settingsButtonWithTitle:@"新版保护地（大富翁）" detail:@"森林首页后台自动完成巡护步数任务、领机会、掷骰子并确认事件" icon:@"dice.fill" action:nil];
    UISwitch *patrolNewSwitch = [[UISwitch alloc] init]; patrolNewSwitch.on = AntForestManager.sharedInstance.enableAutoPatrolNew; patrolNewSwitch.translatesAutoresizingMaskIntoConstraints = NO; [patrolNewSwitch addTarget:self action:@selector(toggleAutoPatrolNew:) forControlEvents:UIControlEventValueChanged]; [patrolNew addSubview:patrolNewSwitch];
    
    UIButton *ecoLife = [self settingsButtonWithTitle:@"光盘行动与绿色打卡" detail:@"森林首页后台自动绿色打卡与光盘行动（首次需手动光盘打卡1次缓存照片ID）" icon:@"fork.knife.circle.fill" action:nil];
    UISwitch *ecoLifeSwitch = [[UISwitch alloc] init]; ecoLifeSwitch.on = AntForestManager.sharedInstance.enableAutoEcoLife; ecoLifeSwitch.translatesAutoresizingMaskIntoConstraints = NO; [ecoLifeSwitch addTarget:self action:@selector(toggleAutoEcoLife:) forControlEvents:UIControlEventValueChanged]; [ecoLife addSubview:ecoLifeSwitch];
    
    [contentView addSubview:quietTipCard]; [contentView addSubview:speedCard]; [contentView addSubview:riskCooldown]; [contentView addSubview:schedule]; [contentView addSubview:step]; [contentView addSubview:water]; [contentView addSubview:rainGrant]; [contentView addSubview:revive]; [contentView addSubview:earn]; [contentView addSubview:ocean]; [contentView addSubview:oceanTasks]; [contentView addSubview:reward]; [contentView addSubview:aiFish]; [contentView addSubview:dodoTasks]; [contentView addSubview:farmTasks]; [contentView addSubview:goldenBean]; [contentView addSubview:manorTasks]; [contentView addSubview:manorHire]; [contentView addSubview:patrolNew]; [contentView addSubview:ecoLife];
    [NSLayoutConstraint activateConstraints:@[
        [contentView.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
        [contentView.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor],
        [contentView.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor],
        [contentView.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor],
        [contentView.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor],
        
        [quietTipCard.topAnchor constraintEqualToAnchor:contentView.topAnchor constant:14], [quietTipCard.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:16], [quietTipCard.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-16],
        [speedCard.topAnchor constraintEqualToAnchor:quietTipCard.bottomAnchor constant:12], [speedCard.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:16], [speedCard.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-16], [speedCard.heightAnchor constraintEqualToConstant:70],
        [riskCooldown.topAnchor constraintEqualToAnchor:speedCard.bottomAnchor constant:12], [riskCooldown.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:16], [riskCooldown.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-16], [riskCooldown.heightAnchor constraintEqualToConstant:70],
        [schedule.topAnchor constraintEqualToAnchor:riskCooldown.bottomAnchor constant:12], [schedule.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:16], [schedule.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-16], [schedule.heightAnchor constraintEqualToConstant:70],
        [step.topAnchor constraintEqualToAnchor:schedule.bottomAnchor constant:12], [step.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [step.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [step.heightAnchor constraintEqualToConstant:70],
        [water.topAnchor constraintEqualToAnchor:step.bottomAnchor constant:12], [water.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [water.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [water.heightAnchor constraintEqualToConstant:70],
        [rainGrant.topAnchor constraintEqualToAnchor:water.bottomAnchor constant:12], [rainGrant.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [rainGrant.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [rainGrant.heightAnchor constraintEqualToConstant:70],
        [revive.topAnchor constraintEqualToAnchor:rainGrant.bottomAnchor constant:12], [revive.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [revive.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [revive.heightAnchor constraintEqualToConstant:70],
        [earn.topAnchor constraintEqualToAnchor:revive.bottomAnchor constant:12], [earn.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [earn.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [earn.heightAnchor constraintEqualToConstant:70],
        [ocean.topAnchor constraintEqualToAnchor:earn.bottomAnchor constant:12], [ocean.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [ocean.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [ocean.heightAnchor constraintEqualToConstant:70],
        [oceanTasks.topAnchor constraintEqualToAnchor:ocean.bottomAnchor constant:12], [oceanTasks.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [oceanTasks.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [oceanTasks.heightAnchor constraintEqualToConstant:70],
        [reward.topAnchor constraintEqualToAnchor:oceanTasks.bottomAnchor constant:12], [reward.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [reward.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [reward.heightAnchor constraintEqualToConstant:70],
        [aiFish.topAnchor constraintEqualToAnchor:reward.bottomAnchor constant:12], [aiFish.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [aiFish.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [aiFish.heightAnchor constraintEqualToConstant:70],
        [dodoTasks.topAnchor constraintEqualToAnchor:aiFish.bottomAnchor constant:12], [dodoTasks.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [dodoTasks.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [dodoTasks.heightAnchor constraintEqualToConstant:70],
        [farmTasks.topAnchor constraintEqualToAnchor:dodoTasks.bottomAnchor constant:12], [farmTasks.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [farmTasks.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [farmTasks.heightAnchor constraintEqualToConstant:70],
        [goldenBean.topAnchor constraintEqualToAnchor:farmTasks.bottomAnchor constant:12], [goldenBean.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [goldenBean.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [goldenBean.heightAnchor constraintEqualToConstant:74],
        [manorTasks.topAnchor constraintEqualToAnchor:goldenBean.bottomAnchor constant:12], [manorTasks.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [manorTasks.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [manorTasks.heightAnchor constraintEqualToConstant:70],
        [manorHire.topAnchor constraintEqualToAnchor:manorTasks.bottomAnchor constant:12], [manorHire.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [manorHire.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [manorHire.heightAnchor constraintEqualToConstant:70],
        [patrolNew.topAnchor constraintEqualToAnchor:manorHire.bottomAnchor constant:12], [patrolNew.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [patrolNew.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [patrolNew.heightAnchor constraintEqualToConstant:70],
        [ecoLife.topAnchor constraintEqualToAnchor:patrolNew.bottomAnchor constant:12], [ecoLife.leadingAnchor constraintEqualToAnchor:schedule.leadingAnchor], [ecoLife.trailingAnchor constraintEqualToAnchor:schedule.trailingAnchor], [ecoLife.heightAnchor constraintEqualToConstant:70],
        [ecoLife.bottomAnchor constraintEqualToAnchor:contentView.bottomAnchor constant:-24],
        
        [reviveSwitch.trailingAnchor constraintEqualToAnchor:revive.trailingAnchor constant:-18], [reviveSwitch.centerYAnchor constraintEqualToAnchor:revive.centerYAnchor],
        [earnSwitch.trailingAnchor constraintEqualToAnchor:earn.trailingAnchor constant:-18], [earnSwitch.centerYAnchor constraintEqualToAnchor:earn.centerYAnchor],
        [oceanSwitch.trailingAnchor constraintEqualToAnchor:ocean.trailingAnchor constant:-18], [oceanSwitch.centerYAnchor constraintEqualToAnchor:ocean.centerYAnchor],
        [oceanTasksSwitch.trailingAnchor constraintEqualToAnchor:oceanTasks.trailingAnchor constant:-18], [oceanTasksSwitch.centerYAnchor constraintEqualToAnchor:oceanTasks.centerYAnchor],
        [rewardSwitch.trailingAnchor constraintEqualToAnchor:reward.trailingAnchor constant:-18], [rewardSwitch.centerYAnchor constraintEqualToAnchor:reward.centerYAnchor],
        [aiFishSwitch.trailingAnchor constraintEqualToAnchor:aiFish.trailingAnchor constant:-18], [aiFishSwitch.centerYAnchor constraintEqualToAnchor:aiFish.centerYAnchor],
        [dodoTasksSwitch.trailingAnchor constraintEqualToAnchor:dodoTasks.trailingAnchor constant:-18], [dodoTasksSwitch.centerYAnchor constraintEqualToAnchor:dodoTasks.centerYAnchor],
        [farmTasksSwitch.trailingAnchor constraintEqualToAnchor:farmTasks.trailingAnchor constant:-18], [farmTasksSwitch.centerYAnchor constraintEqualToAnchor:farmTasks.centerYAnchor],
        [goldenBeanSwitch.trailingAnchor constraintEqualToAnchor:goldenBean.trailingAnchor constant:-18], [goldenBeanSwitch.centerYAnchor constraintEqualToAnchor:goldenBean.centerYAnchor],
        [manorTasksSwitch.trailingAnchor constraintEqualToAnchor:manorTasks.trailingAnchor constant:-18], [manorTasksSwitch.centerYAnchor constraintEqualToAnchor:manorTasks.centerYAnchor],
        [patrolNewSwitch.trailingAnchor constraintEqualToAnchor:patrolNew.trailingAnchor constant:-18], [patrolNewSwitch.centerYAnchor constraintEqualToAnchor:patrolNew.centerYAnchor],
        [ecoLifeSwitch.trailingAnchor constraintEqualToAnchor:ecoLife.trailingAnchor constant:-18], [ecoLifeSwitch.centerYAnchor constraintEqualToAnchor:ecoLife.centerYAnchor],
    ]];
}

- (UIButton *)settingsButtonWithTitle:(NSString *)title detail:(NSString *)detail icon:(NSString *)icon action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem]; button.backgroundColor = UIColor.systemBackgroundColor; button.layer.cornerRadius = 16; button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft; button.translatesAutoresizingMaskIntoConstraints = NO; if (action) [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:icon]]; image.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0]; image.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *titleLabel = [[UILabel alloc] init]; titleLabel.text = title; titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; titleLabel.textColor = UIColor.labelColor; titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *detailLabel = [[UILabel alloc] init]; detailLabel.text = detail; detailLabel.font = [UIFont systemFontOfSize:11]; detailLabel.textColor = UIColor.secondaryLabelColor; detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    detailLabel.tag = 1002;
    detailLabel.numberOfLines = 2;
    detailLabel.adjustsFontSizeToFitWidth = YES;
    detailLabel.minimumScaleFactor = 0.75;
    UIImageView *chevron = action ? [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]] : nil; chevron.tintColor = UIColor.systemGray3Color; chevron.translatesAutoresizingMaskIntoConstraints = NO;
    [button addSubview:image]; [button addSubview:titleLabel]; [button addSubview:detailLabel]; if (chevron) [button addSubview:chevron];
    [NSLayoutConstraint activateConstraints:@[
        [image.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:18], [image.centerYAnchor constraintEqualToAnchor:button.centerYAnchor], [image.widthAnchor constraintEqualToConstant:22], [image.heightAnchor constraintEqualToConstant:22],
        [titleLabel.topAnchor constraintEqualToAnchor:button.topAnchor constant:12], [titleLabel.leadingAnchor constraintEqualToAnchor:image.trailingAnchor constant:12],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:button.trailingAnchor constant:-76],
        [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:3], [detailLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [detailLabel.trailingAnchor constraintLessThanOrEqualToAnchor:button.trailingAnchor constant:-76],
    ]];
    if (chevron) [NSLayoutConstraint activateConstraints:@[[chevron.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-18], [chevron.centerYAnchor constraintEqualToAnchor:button.centerYAnchor]]];
    return button;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateRiskCooldownButtonAppearance];
    if (self.rainGrantButton) {
        UILabel *detailLabel = (UILabel *)[self.rainGrantButton viewWithTag:1002];
        if (detailLabel) {
            NSUInteger rainGrantCount = AntForestManager.sharedInstance.energyRainGrantFriends.count;
            detailLabel.text = [NSString stringWithFormat:@"已选 %lu 位好友；森林首页后台满分收能量雨，仅向已选好友赠送以获第 2 场（未选不送）", (unsigned long)rainGrantCount];
        }
    }
    if (self.manorHireButton) {
        UILabel *detailLabel = (UILabel *)[self.manorHireButton viewWithTag:1002];
        if (detailLabel) {
            BOOL manorHireEnabled = AntForestManager.sharedInstance.enableManorHire;
            NSUInteger manorHireCount = AntForestManager.sharedInstance.manorHireFriendIds.count;
            detailLabel.text = !manorHireEnabled
                ? @"已关闭；点击进入可开启自动雇佣并指定好友小鸡打工"
                : (manorHireCount > 0
                    ? [NSString stringWithFormat:@"已开启（已选 %lu 位好友）；按顺序顺延补满 2 个打工位，被召回自动补雇", (unsigned long)manorHireCount]
                    : @"已开启（自动好友榜）；未指定好友时从庄园好友榜自动雇佣");
        }
    }
}
- (void)showSchedule { [self.navigationController pushViewController:[[AntForestSchedulePanel alloc] init] animated:YES]; }
- (void)showStepSimulator { [self.navigationController pushViewController:[[AntForestStepSimulatorPanel alloc] init] animated:YES]; }
- (void)showWater { [self.navigationController pushViewController:[[AntForestWaterPanel alloc] init] animated:YES]; }
- (void)showRainGrant { [self.navigationController pushViewController:[[AntForestRainGrantPanel alloc] init] animated:YES]; }
- (void)showManorHire { [self.navigationController pushViewController:[[AntForestManorHirePanel alloc] init] animated:YES]; }
- (void)updateRewardButtonDetail {
    if (!self.rewardButton) return;
    UILabel *detailLabel = (UILabel *)[self.rewardButton viewWithTag:1002];
    if (detailLabel) {
        NSString *currentRewardStartTime = AntForestManager.sharedInstance.rewardTaskStartTime ?: @"07:00";
        detailLabel.text = [NSString stringWithFormat:@"每日 %@ 开启（点击改时刻）；森林首页后台自动签到、领奖励/阶梯奖、寻宝与绿洲乐园任务/开宝箱", currentRewardStartTime];
    }
}
- (void)showRewardTimePicker {
    NSString *currentTime = AntForestManager.sharedInstance.rewardTaskStartTime ?: @"07:00";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"HH:mm";
    NSDate *currentDate = [formatter dateFromString:currentTime] ?: [formatter dateFromString:@"07:00"] ?: [NSDate date];
    
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"设置任务开始时间"
                                                                   message:@"请选择每日开始执行日常任务的时间（默认 07:00）。\n注：每日 00:00~00:30 与 07:00~07:30 为能量优先静默期，暂停所有日常任务。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.preferredContentSize = CGSizeMake(270, 160);
    UIDatePicker *picker = [[UIDatePicker alloc] initWithFrame:CGRectMake(0, 0, 270, 160)];
    picker.datePickerMode = UIDatePickerModeTime;
    if (@available(iOS 13.4, *)) {
        picker.preferredDatePickerStyle = UIDatePickerStyleWheels;
    }
    picker.date = currentDate;
    [vc.view addSubview:picker];
    [alert setValue:vc forKey:@"contentViewController"];
    
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存设置" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSString *newTime = [formatter stringFromDate:picker.date];
        AntForestManager.sharedInstance.rewardTaskStartTime = newTime;
        [NSUserDefaults.standardUserDefaults setObject:newTime forKey:@"rewardTaskStartTime"];
        [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"领奖励 · 任务每日开始时间已设置为 %@", newTime]];
        [weakSelf updateRewardButtonDetail];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)updateRiskCooldownButtonAppearance {
    if (!self.riskCooldownButton) return;
    BOOL active = [AntForestManager.sharedInstance isForestRiskCooldownActive];
    UILabel *detailLabel = (UILabel *)[self.riskCooldownButton viewWithTag:1002];
    if (detailLabel) {
        detailLabel.text = [AntForestManager.sharedInstance forestRiskCooldownStatusText];
        detailLabel.textColor = active ? [UIColor systemOrangeColor] : UIColor.secondaryLabelColor;
    }
    self.riskCooldownButton.backgroundColor = active
        ? [UIColor colorWithRed:1.0 green:0.58 blue:0.0 alpha:0.12]
        : UIColor.systemBackgroundColor;
}

- (void)handleRiskCooldownTap {
    BOOL active = [AntForestManager.sharedInstance isForestRiskCooldownActive];
    if (!active) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"风控保护状态正常" message:@"当前森林与蚂蚁庄园均未冷却。\n\n触发规则：\n• 森林偶发“请稍后再试/频繁”先自动重试 2 次，连续第 3 次轻冷却 30 分钟；明确风控先保留 1 次重试，连续第 2 次冷却 2 小时（天后再试为 24 小时）；\n• 蚂蚁庄园检测到“访问被拒绝/代理/VPN”等风控时独立冷却 45 分钟，不影响森林收能量；\n• 任意冷却期间均可随时点此手动解除。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"手动解除风控冷却？" message:@"解除后会立刻恢复好友能量收取与后台日常任务。\n\n建议确认账号已恢复正常或先切换为「安全」收取节奏后再解除。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"暂不解除" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"立即解除冷却" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [AntForestManager.sharedInstance clearForestRiskCooldownManually];
        [weakSelf updateRiskCooldownButtonAppearance];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)changeCollectSpeedMode:(UISegmentedControl *)sender {
    NSInteger mode = sender.selectedSegmentIndex;
    if (mode < 0 || mode > 2) mode = 0;
    AntForestManager.sharedInstance.collectSpeedMode = mode;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:@"collectSpeedMode"];
    if (self.speedModeDetailLabel) {
        self.speedModeDetailLabel.text = (mode == 2)
            ? @"极快速度抢收，容易触发蚂蚁森林封控（自担风险）"
            : ((mode == 1)
                ? @"速度稍快一些，收能量更省时"
                : @"慢速模拟真人，更不容易被限制（推荐）");
        self.speedModeDetailLabel.textColor = (mode == 2) ? UIColor.systemOrangeColor : UIColor.secondaryLabelColor;
    }
    NSString *modeLog = (mode == 2)
        ? @"收取节奏：已切换为【极速档】（极快速度抢收，容易触发蚂蚁森林封控）"
        : ((mode == 1)
            ? @"收取节奏：已切换为【均衡档】（收能量更快）"
            : @"收取节奏：已切换为【安全档】（慢速防限制推荐）");
    [AntForestManager.sharedInstance recordStage:modeLog];
}
- (void)toggleAutoRevive:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoRevive = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoRevive"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"复活能量 · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoEarn:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoEarn = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoEarn"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"打地鼠 · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleCleanOcean:(UISwitch *)sender { AntForestManager.sharedInstance.enableCleanOcean = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableCleanOcean"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"神奇海洋 · 自动清理已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoOceanTasks:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoOceanTasks = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoOceanTasks"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"神奇海洋 · 自动任务已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoRewardTasks:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoRewardTasks = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoRewardTasks"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"领奖励与森林寻宝 · 自动处理已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoAIFish:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoAIFish = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoAIFish"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"AI摸鱼 · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoDodoTasks:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoDodoTasks = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoDodoTasks"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"神奇物种 · 自动任务已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoFarmTasks:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoFarmTasks = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoFarmTasks"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"芭芭农场 · 做任务集肥料已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoGoldenBean:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoGoldenBean = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoGoldenBean"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"金豆夺宝 · 攒豆联动抽抽乐已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoManor:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoManor = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoManor"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"蚂蚁庄园 · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoPatrolNew:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoPatrolNew = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoPatrolNew"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"新版保护地（大富翁） · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)toggleAutoEcoLife:(UISwitch *)sender { AntForestManager.sharedInstance.enableAutoEcoLife = sender.on; [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableAutoEcoLife"]; [AntForestManager.sharedInstance recordStage:[NSString stringWithFormat:@"光盘行动与绿色打卡 · 功能已%@", sender.on ? @"开启" : @"关闭"]]; }
- (void)showChangelog {
    AntForestChangelogPanel *panel = [[AntForestChangelogPanel alloc] init];
    [self.navigationController pushViewController:panel animated:YES];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

@end

@implementation AntForestLogPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.97 green:0.98 blue:0.99 alpha:1.0];

    UIView *grabber = [[UIView alloc] init];
    grabber.backgroundColor = [UIColor systemGray3Color];
    grabber.layer.cornerRadius = 3;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *titleIcon = [self iconWithName:@"leaf.fill" size:22];
    titleIcon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *title = [[UILabel alloc] init];
    title.text = @"收取记录";
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textColor = [UIColor colorWithRed:0.09 green:0.23 blue:0.16 alpha:1.0];
    title.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *settingsButton = [self topBarButtonWithIcon:@"gearshape.fill" action:@selector(showSettings) accessibilityLabel:@"功能设置"];
    UIButton *copyButton = [self topBarButtonWithIcon:@"doc.on.doc.fill" action:@selector(copyDiagnosticLogs:) accessibilityLabel:@"复制日志"];
    UIButton *clearButton = [self topBarButtonWithIcon:@"trash.fill" action:@selector(clearLogs) accessibilityLabel:@"清空日志"];

    UIStackView *stats = [[UIStackView alloc] init];
    stats.axis = UILayoutConstraintAxisHorizontal;
    stats.distribution = UIStackViewDistributionFill;
    stats.alignment = UIStackViewAlignmentCenter;
    stats.translatesAutoresizingMaskIntoConstraints = NO;
    self.todayLabel = [self statLabelWithPrefix:@"今日\n"];
    self.totalLabel = [self statLabelWithPrefix:@"累计\n"];
    UIStackView *todayStat = [self statWithIcon:@"tray.full.fill" label:self.todayLabel];
    UIStackView *totalStat = [self statWithIcon:@"house.fill" label:self.totalLabel];
    totalStat.layoutMargins = UIEdgeInsetsMake(0, 20, 0, 0);
    totalStat.layoutMarginsRelativeArrangement = YES;
    UIView *divider = [[UIView alloc] init];
    divider.backgroundColor = [UIColor systemGray5Color];
    [divider.widthAnchor constraintEqualToConstant:1].active = YES;
    [divider.heightAnchor constraintEqualToConstant:44].active = YES;
    [stats addArrangedSubview:todayStat];
    [stats addArrangedSubview:divider];
    [stats addArrangedSubview:totalStat];
    [todayStat.widthAnchor constraintEqualToAnchor:totalStat.widthAnchor].active = YES;

    UIView *autoIcon = [self iconWithName:@"bag.fill" size:24];
    UILabel *autoLabel = [[UILabel alloc] init];
    autoLabel.text = @"收取好友能量";
    autoLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    autoLabel.textColor = UIColor.labelColor;
    UILabel *autoDetail = [[UILabel alloc] init];
    autoDetail.text = @"扫描好友森林并自动收取成熟能量";
    autoDetail.font = [UIFont systemFontOfSize:12];
    autoDetail.textColor = UIColor.secondaryLabelColor;
    autoDetail.adjustsFontSizeToFitWidth = YES;
    autoDetail.minimumScaleFactor = 0.8;
    UIStackView *autoText = [[UIStackView alloc] initWithArrangedSubviews:@[autoLabel, autoDetail]];
    autoText.axis = UILayoutConstraintAxisVertical;
    autoText.spacing = 3;
    UISwitch *autoSwitch = [[UISwitch alloc] init];
    autoSwitch.on = ((AntForestManager *)[AntForestManager sharedInstance]).enableAutoCollect;
    [autoSwitch addTarget:self action:@selector(toggleAutoCollect:) forControlEvents:UIControlEventValueChanged];
    UIStackView *autoLeading = [[UIStackView alloc] initWithArrangedSubviews:@[autoIcon, autoText]];
    autoLeading.spacing = 10;
    autoLeading.alignment = UIStackViewAlignmentCenter;
    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = autoSwitch.on ? @"已开启" : @"已关闭";
    self.statusLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    UIStackView *autoTrailing = [[UIStackView alloc] initWithArrangedSubviews:@[autoSwitch, self.statusLabel]];
    autoTrailing.axis = UILayoutConstraintAxisVertical;
    autoTrailing.alignment = UIStackViewAlignmentCenter;
    autoTrailing.spacing = 2;
    [autoTrailing.widthAnchor constraintEqualToConstant:51].active = YES;
    UIStackView *autoRow = [[UIStackView alloc] initWithArrangedSubviews:@[autoLeading, autoTrailing]];
    autoRow.alignment = UIStackViewAlignmentCenter;
    autoRow.distribution = UIStackViewDistributionEqualSpacing;
    autoRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *selfIcon = [self iconWithName:@"person.fill" size:24];
    UILabel *selfLabel = [[UILabel alloc] init];
    selfLabel.text = @"收取自己能量";
    selfLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    selfLabel.textColor = UIColor.labelColor;
    UILabel *selfDetail = [[UILabel alloc] init];
    selfDetail.text = @"优先收取本人森林产生的成熟能量";
    selfDetail.font = [UIFont systemFontOfSize:12];
    selfDetail.textColor = UIColor.secondaryLabelColor;
    selfDetail.adjustsFontSizeToFitWidth = YES;
    selfDetail.minimumScaleFactor = 0.8;
    UIStackView *selfText = [[UIStackView alloc] initWithArrangedSubviews:@[selfLabel, selfDetail]];
    selfText.axis = UILayoutConstraintAxisVertical;
    selfText.spacing = 3;
    UISwitch *selfSwitch = [[UISwitch alloc] init];
    selfSwitch.on = [AntForestManager sharedInstance].enableSelfCollect;
    [selfSwitch addTarget:self action:@selector(toggleSelfCollect:) forControlEvents:UIControlEventValueChanged];
    UIStackView *selfLeading = [[UIStackView alloc] initWithArrangedSubviews:@[selfIcon, selfText]];
    selfLeading.spacing = 10; selfLeading.alignment = UIStackViewAlignmentCenter;
    UIStackView *selfRow = [[UIStackView alloc] initWithArrangedSubviews:@[selfLeading, selfSwitch]];
    selfRow.alignment = UIStackViewAlignmentCenter; selfRow.distribution = UIStackViewDistributionEqualSpacing; selfRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *rainIcon = [self iconWithName:@"cloud.rain.fill" size:24];
    UILabel *rainLabel = [[UILabel alloc] init];
    rainLabel.text = @"自动能量雨";
    rainLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    rainLabel.textColor = UIColor.labelColor;
    UILabel *rainDetail = [[UILabel alloc] init];
    rainDetail.text = @"首页后台满分收能量雨（设置页指定赠好友）";
    rainDetail.font = [UIFont systemFontOfSize:11.5];
    rainDetail.textColor = UIColor.secondaryLabelColor;
    rainDetail.numberOfLines = 0;
    UIStackView *rainText = [[UIStackView alloc] initWithArrangedSubviews:@[rainLabel, rainDetail]];
    rainText.axis = UILayoutConstraintAxisVertical;
    rainText.spacing = 2;
    UISwitch *rainSwitch = [[UISwitch alloc] init];
    rainSwitch.on = ((AntForestManager *)[AntForestManager sharedInstance]).enableAutoRain;
    [rainSwitch addTarget:self action:@selector(toggleAutoRain:) forControlEvents:UIControlEventValueChanged];
    [rainSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [rainSwitch setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *rainLeading = [[UIStackView alloc] initWithArrangedSubviews:@[rainIcon, rainText]];
    rainLeading.spacing = 10;
    rainLeading.alignment = UIStackViewAlignmentCenter;
    UIStackView *rainRow = [[UIStackView alloc] initWithArrangedSubviews:@[rainLeading, rainSwitch]];
    rainRow.alignment = UIStackViewAlignmentCenter;
    rainRow.distribution = UIStackViewDistributionFill;
    rainRow.spacing = 10;
    rainRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *loopIcon = [self iconWithName:@"clock.arrow.circlepath" size:24];
    UILabel *loopLabel = [[UILabel alloc] init];
    loopLabel.text = @"后台循环";
    loopLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    loopLabel.textColor = UIColor.labelColor;
    UILabel *loopDetail = [[UILabel alloc] init];
    loopDetail.text = @"每隔设定分钟自动巡检收能量、照看庄园与任务";
    loopDetail.font = [UIFont systemFontOfSize:11.5];
    loopDetail.textColor = UIColor.secondaryLabelColor;
    loopDetail.numberOfLines = 0;
    UIStackView *loopText = [[UIStackView alloc] initWithArrangedSubviews:@[loopLabel, loopDetail]];
    loopText.axis = UILayoutConstraintAxisVertical;
    loopText.spacing = 2;
    UIButton *intervalButton = [UIButton buttonWithType:UIButtonTypeSystem];
    intervalButton.layer.borderWidth = 1; intervalButton.layer.borderColor = UIColor.systemGray5Color.CGColor; intervalButton.layer.cornerRadius = 10;
    intervalButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [intervalButton addTarget:self action:@selector(showIntervalSettings) forControlEvents:UIControlEventTouchUpInside];
    self.intervalButton = intervalButton;
    [self updateIntervalLabel];
    UISwitch *loopSwitch = [[UISwitch alloc] init];
    loopSwitch.on = [AntForestManager sharedInstance].enableBackgroundLoop;
    [loopSwitch addTarget:self action:@selector(toggleBackgroundLoop:) forControlEvents:UIControlEventValueChanged];
    UIStackView *loopLeading = [[UIStackView alloc] initWithArrangedSubviews:@[loopIcon, loopText]];
    loopLeading.spacing = 10; loopLeading.alignment = UIStackViewAlignmentCenter;
    [intervalButton.widthAnchor constraintEqualToConstant:70].active = YES;
    UIStackView *loopControls = [[UIStackView alloc] initWithArrangedSubviews:@[intervalButton, loopSwitch]];
    loopControls.spacing = 8; loopControls.alignment = UIStackViewAlignmentCenter;
    [loopControls setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [loopControls setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *loopRow = [[UIStackView alloc] initWithArrangedSubviews:@[loopLeading, loopControls]];
    loopRow.alignment = UIStackViewAlignmentCenter; loopRow.distribution = UIStackViewDistributionFill; loopRow.spacing = 10; loopRow.translatesAutoresizingMaskIntoConstraints = NO;

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.separatorColor = [UIColor systemGray5Color];
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 20, 0, 20);
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor whiteColor];
    card.layer.cornerRadius = 20;
    card.layer.borderWidth = 1;
    card.layer.borderColor = [UIColor systemGray5Color].CGColor;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *divider0 = [[UIView alloc] init]; divider0.backgroundColor = UIColor.systemGray5Color; divider0.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *divider1 = [[UIView alloc] init]; divider1.backgroundColor = UIColor.systemGray5Color; divider1.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *divider2 = [[UIView alloc] init]; divider2.backgroundColor = UIColor.systemGray5Color; divider2.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:grabber];
    UIButton *versionButton = [UIButton buttonWithType:UIButtonTypeSystem];
#if ENABLE_RAIN_CANVAS_PROBE
    [versionButton setTitle:@"当前版本：v3.3.3 能量雨画布探针版 · 更新日志 ›" forState:UIControlStateNormal];
#elif ENABLE_PROBE_LOGS
    [versionButton setTitle:@"当前版本：v3.3.3 能量雨探针版 · 更新日志 ›" forState:UIControlStateNormal];
#else
    [versionButton setTitle:@"当前版本：v3.3.3 正式版 · 更新日志 ›" forState:UIControlStateNormal];
#endif
    versionButton.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
    [versionButton setTitleColor:[UIColor systemGray2Color] forState:UIControlStateNormal];
    [versionButton addTarget:self action:@selector(showChangelog) forControlEvents:UIControlEventTouchUpInside];
    versionButton.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:titleIcon];
    [self.view addSubview:title];
    [self.view addSubview:settingsButton];
    [self.view addSubview:copyButton];
    [self.view addSubview:clearButton];
    [self.view addSubview:stats];
    [self.view addSubview:card];
    [self.view addSubview:self.tableView];
    [self.view addSubview:versionButton];
    [card addSubview:autoRow];
    [card addSubview:selfRow];
    [card addSubview:rainRow];
    [card addSubview:loopRow];
    [card addSubview:divider0]; [card addSubview:divider1]; [card addSubview:divider2];
    [NSLayoutConstraint activateConstraints:@[
        [grabber.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:10],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:44], [grabber.heightAnchor constraintEqualToConstant:6],
        [titleIcon.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [titleIcon.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [titleIcon.widthAnchor constraintEqualToConstant:30], [titleIcon.heightAnchor constraintEqualToConstant:30],
        [title.topAnchor constraintEqualToAnchor:grabber.bottomAnchor constant:12],
        [title.leadingAnchor constraintEqualToAnchor:titleIcon.trailingAnchor constant:10],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:settingsButton.leadingAnchor constant:-10],
        [settingsButton.trailingAnchor constraintEqualToAnchor:copyButton.leadingAnchor constant:-8],
        [settingsButton.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [copyButton.trailingAnchor constraintEqualToAnchor:clearButton.leadingAnchor constant:-8],
        [copyButton.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [clearButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
        [clearButton.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [stats.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12],
        [stats.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [stats.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [card.topAnchor constraintEqualToAnchor:stats.bottomAnchor constant:12],
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        
        [autoRow.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [autoRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [autoRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [autoLeading.trailingAnchor constraintLessThanOrEqualToAnchor:autoTrailing.leadingAnchor constant:-10],
        
        [selfRow.topAnchor constraintEqualToAnchor:autoRow.bottomAnchor constant:10],
        [selfRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [selfRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [selfLeading.trailingAnchor constraintLessThanOrEqualToAnchor:selfSwitch.leadingAnchor constant:-10],
        
        [divider0.topAnchor constraintEqualToAnchor:selfRow.topAnchor constant:-5],
        [divider0.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16], [divider0.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16], [divider0.heightAnchor constraintEqualToConstant:1],
        
        [rainRow.topAnchor constraintEqualToAnchor:selfRow.bottomAnchor constant:10],
        [rainRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [rainRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [rainLeading.trailingAnchor constraintLessThanOrEqualToAnchor:rainSwitch.leadingAnchor constant:-10],
        
        [divider1.topAnchor constraintEqualToAnchor:rainRow.topAnchor constant:-5],
        [divider1.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16], [divider1.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16], [divider1.heightAnchor constraintEqualToConstant:1],
        
        [loopRow.topAnchor constraintEqualToAnchor:rainRow.bottomAnchor constant:10],
        [loopRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [loopRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [loopLeading.trailingAnchor constraintLessThanOrEqualToAnchor:loopControls.leadingAnchor constant:-10],
        
        [divider2.topAnchor constraintEqualToAnchor:loopRow.topAnchor constant:-5],
        [divider2.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16], [divider2.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16], [divider2.heightAnchor constraintEqualToConstant:1],
        
        [card.bottomAnchor constraintEqualToAnchor:loopRow.bottomAnchor constant:10],
        [self.tableView.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:8],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.tableView.bottomAnchor constraintEqualToAnchor:versionButton.topAnchor constant:-4],
        [versionButton.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [versionButton.heightAnchor constraintEqualToConstant:24],
        [versionButton.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-2],
    ]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onLogUpdated) name:@"LogUpdated" object:nil];
    [self refresh];
}

- (UIView *)iconWithName:(NSString *)name size:(CGFloat)size {
    UIImageView *imageView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:name]];
    imageView.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    imageView.contentMode = UIViewContentModeScaleAspectFit;
    if (size <= 26) {
        UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
        badge.backgroundColor = [UIColor colorWithRed:0.90 green:0.95 blue:0.91 alpha:1.0];
        badge.layer.cornerRadius = 15;
        imageView.frame = CGRectMake(8, 8, 14, 14);
        [badge addSubview:imageView];
        [badge.widthAnchor constraintEqualToConstant:30].active = YES;
        [badge.heightAnchor constraintEqualToConstant:30].active = YES;
        return badge;
    }
    return imageView;
}

- (UIButton *)topBarButtonWithIcon:(NSString *)iconName action:(SEL)action accessibilityLabel:(NSString *)label {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:iconName withConfiguration:config];
    [btn setImage:img forState:UIControlStateNormal];
    btn.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
    btn.backgroundColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:0.08];
    btn.layer.cornerRadius = 17;
    btn.layer.masksToBounds = YES;
    btn.accessibilityLabel = label;
    if (action) [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn.widthAnchor constraintEqualToConstant:34].active = YES;
    [btn.heightAnchor constraintEqualToConstant:34].active = YES;
    return btn;
}

- (UILabel *)statLabelWithPrefix:(NSString *)prefix {
    UILabel *label = [[UILabel alloc] init];
    label.numberOfLines = 2;
    label.font = [UIFont monospacedDigitSystemFontOfSize:18 weight:UIFontWeightBold];
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.72;
    label.textColor = [UIColor colorWithRed:0.09 green:0.23 blue:0.16 alpha:1.0];
    return label;
}

- (UIStackView *)statWithIcon:(NSString *)icon label:(UILabel *)label {
    UIView *badge = [self iconWithName:icon size:24];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[badge, label]];
    stack.spacing = 8;
    stack.alignment = UIStackViewAlignmentCenter;
    return stack;
}

- (void)onLogUpdated {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0.15];
}

- (void)refresh {
    AntForestManager *manager = [AntForestManager sharedInstance];
    [manager checkAndResetTodayEnergyIfNeeded];
    self.todayLabel.text = [NSString stringWithFormat:@"今日\n%ld g", (long)manager.todayCollectedEnergy];
    if (manager.totalCollectedEnergy >= 1000) {
        self.totalLabel.text = [NSString stringWithFormat:@"累计\n%.2f kg", manager.totalCollectedEnergy / 1000.0];
    } else {
        self.totalLabel.text = [NSString stringWithFormat:@"累计\n%ld g", (long)manager.totalCollectedEnergy];
    }
    [self.tableView reloadData];
}

- (void)toggleAutoCollect:(UISwitch *)sender {
    AntForestManager *manager = [AntForestManager sharedInstance];
    manager.enableAutoCollect = sender.on;
    self.statusLabel.text = sender.on ? @"已开启" : @"已关闭";
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"enableAutoCollect"];
    [manager recordStage:[NSString stringWithFormat:@"收取 · 收取好友能量已%@", sender.on ? @"开启" : @"关闭"]];
    if (sender.on) {
        if (manager.enableBackgroundLoop) [manager startAutoCollectTimerWithInterval:manager.collectInterval ?: 300];
        [manager startScheduledCollectTimer];
        if (!manager.enableBackgroundLoop && manager.jsBridge) [manager autoCollectBubbles];
    } else if (![manager hasAnyAutomationEnabled]) {
        [manager stopAutoCollectTimer];
        [manager.scheduledCollectTimer invalidate];
        manager.scheduledCollectTimer = nil;
    }
}

- (void)toggleSelfCollect:(UISwitch *)sender {
    AntForestManager *manager = AntForestManager.sharedInstance;
    manager.enableSelfCollect = sender.on;
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableSelfCollect"];
    [manager recordStage:[NSString stringWithFormat:@"收取 · 收取自己能量已%@", sender.on ? @"开启" : @"关闭"]];
    if (sender.on) {
        if (manager.enableBackgroundLoop && !manager.autoCollectTimer) {
            [manager startAutoCollectTimerWithInterval:manager.collectInterval ?: 300];
        }
        [manager startScheduledCollectTimer];
        if (manager.jsBridge) {
            [manager queryMyBubbles];
        }
    }
}

- (void)toggleAutoRain:(UISwitch *)sender {
    AntForestManager *manager = [AntForestManager sharedInstance];
    manager.enableAutoRain = sender.on;
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"enableAutoRain"];
}

- (void)updateIntervalLabel {
    NSInteger minutes = MAX(1, [NSUserDefaults.standardUserDefaults integerForKey:@"backgroundIntervalMinutes"] ?: 5);
    [self.intervalButton setTitle:[NSString stringWithFormat:@"%ld 分钟", (long)minutes] forState:UIControlStateNormal];
}

- (void)showIntervalSettings {
    AntForestIntervalPanel *settings = [[AntForestIntervalPanel alloc] init];
    settings.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) settings.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.mediumDetent];
    [self presentViewController:settings animated:YES completion:nil];
}

- (void)toggleBackgroundLoop:(UISwitch *)sender {
    AntForestManager *manager = AntForestManager.sharedInstance;
    manager.enableBackgroundLoop = sender.on;
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableBackgroundLoop"];
    [manager recordStage:[NSString stringWithFormat:@"收取 · 后台循环已%@", sender.on ? @"开启" : @"关闭"]];
    if (sender.on && [manager hasAnyAutomationEnabled]) [manager startAutoCollectTimerWithInterval:manager.collectInterval ?: 300]; else [manager stopAutoCollectTimer];
}

- (void)toggleScheduledCollect:(UISwitch *)sender {
    AntForestManager *manager = AntForestManager.sharedInstance;
    manager.enableScheduledCollect = sender.on;
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:@"enableScheduledCollect"];
    if ([manager hasAnyAutomationEnabled]) [manager startScheduledCollectTimer];
}

- (void)showSettings {
    AntForestSettingsPanel *settings = [[AntForestSettingsPanel alloc] init];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:settings];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)showChangelog {
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:[[AntForestChangelogPanel alloc] init]];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)clearLogs {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清理选项" message:@"请选择您需要执行的清理操作：" preferredStyle:UIAlertControllerStyleActionSheet];
    
    [alert addAction:[UIAlertAction actionWithTitle:@"仅清空运行日志（保留今日/累计克数）" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        AntForestManager *manager = [AntForestManager sharedInstance];
        [manager.logRecord removeAllObjects];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"logRecord"];
        [manager clearProbeLogs];
        [self refresh];
    }]];
    
    [alert addAction:[UIAlertAction actionWithTitle:@"清空日志并重置能量统计克数" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        AntForestManager *manager = [AntForestManager sharedInstance];
        [manager.logRecord removeAllObjects];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"logRecord"];
        [manager clearProbeLogs];
        manager.todayCollectedEnergy = 0;
        manager.totalCollectedEnergy = 0;
        [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:@"todayCollectedEnergy"];
        [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:@"totalCollectedEnergy"];
        [self refresh];
    }]];
    
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    
    if (alert.popoverPresentationController) {
        alert.popoverPresentationController.sourceView = self.view;
        alert.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
    }
    
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)copyDiagnosticLogs:(UIButton *)sender {
    AntForestManager *manager = AntForestManager.sharedInstance;
    [manager checkAndResetTodayEnergyIfNeeded];
    NSArray *logs = manager.logRecord.reverseObjectEnumerator.allObjects;
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(NSString *log, __unused NSDictionary *bindings) {
        return log.length > 0 && ![log containsString:@"[Diag]"] && ![log containsString:@"诊断 ·"];
    }];
    NSArray *records = [logs filteredArrayUsingPredicate:predicate];
    NSString *rewardDesc = manager.enableAutoRewardTasks ? [NSString stringWithFormat:@"开（每日 %@）", manager.rewardTaskStartTime ?: @"07:00"] : @"关";
    NSString *header = [NSString stringWithFormat:@"AntForestPort-Ocean 收取日志（v3.3.3）\n导出时间：%@\n配置：收取好友能量=%@，收取自己=%@，收取节奏=%@，自动能量雨=%@，赚能量（打地鼠玩法）=%@，神奇海洋清理=%@，神奇海洋任务=%@，领奖励与森林寻宝=%@，AI摸鱼=%@，神奇物种任务=%@，芭芭农场做任务集肥料=%@，金豆夺宝=%@，蚂蚁庄园=%@，庄园雇佣小鸡=%@，新版保护地（大富翁）=%@，光盘与绿色打卡=%@，自动复活好友过期能量=%@，后台循环=%@，循环间隔=%ld 秒，定时收取=%@，打开蚂蚁森林自动浇水=%@，定时自动浇水=%@（%ld g，%lu 位好友），步数模拟=%@\n统计：今日=%ld g，累计=%ld g，日志条目=%lu\n\n",
                      getCurrentDateTimeString(), manager.enableAutoCollect ? @"开" : @"关", manager.enableSelfCollect ? @"开" : @"关", (manager.collectSpeedMode == 2 ? @"极速" : (manager.collectSpeedMode == 1 ? @"均衡" : @"安全")), manager.enableAutoRain ? @"开" : @"关", manager.enableAutoEarn ? @"开" : @"关", manager.enableCleanOcean ? @"开" : @"关", manager.enableAutoOceanTasks ? @"开" : @"关", rewardDesc, manager.enableAutoAIFish ? @"开" : @"关", manager.enableAutoDodoTasks ? @"开" : @"关", manager.enableAutoFarmTasks ? @"开" : @"关", manager.enableAutoGoldenBean ? @"开" : @"关", manager.enableAutoManor ? @"开" : @"关", manager.enableManorHire ? @"开" : @"关", manager.enableAutoPatrolNew ? @"开" : @"关", manager.enableAutoEcoLife ? @"开" : @"关", manager.enableAutoRevive ? @"开" : @"关", manager.enableBackgroundLoop ? @"开" : @"关", (long)manager.collectInterval, manager.enableScheduledCollect ? @"开" : @"关", manager.enableWaterOnLaunch ? @"开" : @"关", manager.enableAutoWater ? @"开" : @"关", (long)manager.waterGrams, (unsigned long)manager.waterFriendIds.count, AFStepSimulator.shared.enabled ? @"开" : @"关", (long)manager.todayCollectedEnergy, (long)manager.totalCollectedEnergy, (unsigned long)records.count];
    NSMutableString *fullOutput = [NSMutableString stringWithString:header];
    if (records.count) {
        [fullOutput appendString:[records componentsJoinedByString:@"\n\n"]];
    } else {
        [fullOutput appendString:@"没有常规收取日志\n"];
    }
    
    NSArray *probes = manager.probeRecords;
    if (probes.count) {
        [fullOutput appendFormat:@"\n\n========================================\n📋 全量抓包探针数据（共 %lu 条）\n========================================\n\n", (unsigned long)probes.count];
        [fullOutput appendString:[probes componentsJoinedByString:@"\n\n"]];
    }
    
    UIPasteboard.generalPasteboard.string = fullOutput;
    [sender setImage:[UIImage systemImageNamed:@"checkmark"] forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [sender setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    });
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return ((AntForestManager *)[AntForestManager sharedInstance]).logRecord.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"LogCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    UIImageView *icon;
    UILabel *label;
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle.fill"]];
        icon.tag = 1;
        icon.tintColor = [UIColor colorWithRed:0.07 green:0.31 blue:0.18 alpha:1.0];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        label = [[UILabel alloc] init];
        label.tag = 2;
        label.font = [UIFont systemFontOfSize:14];
        label.numberOfLines = 0;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:icon];
        [cell.contentView addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
            [icon.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:24], [icon.heightAnchor constraintEqualToConstant:24],
            [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
            [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-20],
            [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        ]];
    } else {
        icon = [cell.contentView viewWithTag:1];
        label = [cell.contentView viewWithTag:2];
    }
    NSArray *logs = ((AntForestManager *)[AntForestManager sharedInstance]).logRecord;
    label.text = logs[logs.count - indexPath.row - 1];
    cell.backgroundColor = [UIColor clearColor];
    return cell;
}

@end

static void showLogPanel(UIButton *button) {
    UIResponder *responder = button;
    while (responder && ![responder isKindOfClass:[UIViewController class]]) responder = responder.nextResponder;
    UIViewController *presenter = (UIViewController *)responder;
    if (!presenter) presenter = [UIApplication sharedApplication].keyWindow.rootViewController;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    if (!presenter) return;
    AntForestLogPanel *panel = [[AntForestLogPanel alloc] init];
    panel.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 16.0, *)) {
        UISheetPresentationControllerDetent *logDetent = [UISheetPresentationControllerDetent customDetentWithIdentifier:@"log" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return MIN(context.maximumDetentValue * 0.88, 740);
        }];
        panel.sheetPresentationController.detents = @[logDetent, [UISheetPresentationControllerDetent largeDetent]];
        panel.sheetPresentationController.selectedDetentIdentifier = @"log";
    } else if (@available(iOS 15.0, *)) {
        panel.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent mediumDetent], [UISheetPresentationControllerDetent largeDetent]];
        panel.sheetPresentationController.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
    }
    [presenter presentViewController:panel animated:YES completion:nil];
}

static BOOL buttonIsCollapsed(UIButton *button) {
    return [objc_getAssociatedObject(button, AntForestButtonCollapsedKey) boolValue];
}

static BOOL buttonIsOnLeft(UIButton *button) {
    NSNumber *side = [[NSUserDefaults standardUserDefaults] objectForKey:AntForestButtonSideKey];
    return side ? side.boolValue : button.center.x <= button.superview.bounds.size.width / 2;
}

static CGFloat buttonCenterY(UIButton *button) {
    UIView *view = button.superview;
    UIEdgeInsets safe = view.safeAreaInsets;
    return MIN(MAX(button.center.y, safe.top + 24), view.bounds.size.height - safe.bottom - 24);
}

static void saveButtonPosition(UIButton *button, BOOL left) {
    UIView *view = button.superview;
    if (!view.bounds.size.width || !view.bounds.size.height) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setFloat:button.center.x / view.bounds.size.width forKey:AntForestButtonXKey];
    [defaults setFloat:button.center.y / view.bounds.size.height forKey:AntForestButtonYKey];
    [defaults setBool:left forKey:AntForestButtonSideKey];
}

static void setButtonCollapsed(UIButton *button, BOOL collapsed, BOOL animated) {
    UIView *view = button.superview;
    if (!view) return;
    BOOL left = buttonIsOnLeft(button);
    UIEdgeInsets safe = view.safeAreaInsets;
    CGFloat scale = 0.72;
    CGFloat visibleWidth = 14;
    CGFloat halfWidth = button.bounds.size.width * scale / 2;
    CGPoint center = CGPointMake(left ? safe.left - halfWidth + visibleWidth : view.bounds.size.width - safe.right + halfWidth - visibleWidth, buttonCenterY(button));
    if (!collapsed) center.x = left ? safe.left + 24 : view.bounds.size.width - safe.right - 24;
    void (^changes)(void) = ^{
        button.transform = collapsed ? CGAffineTransformMakeScale(scale, scale) : CGAffineTransformIdentity;
        button.alpha = collapsed ? 0.88 : 1.0;
        button.center = center;
    };
    if (animated) [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:changes completion:nil];
    else changes();
    objc_setAssociatedObject(button, AntForestButtonCollapsedKey, @(collapsed), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void scheduleButtonCollapse(UIButton *button) {
    NSInteger token = [objc_getAssociatedObject(button, AntForestButtonCollapseTokenKey) integerValue] + 1;
    objc_setAssociatedObject(button, AntForestButtonCollapseTokenKey, @(token), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (button.superview && [objc_getAssociatedObject(button, AntForestButtonCollapseTokenKey) integerValue] == token) {
            setButtonCollapsed(button, YES, YES);
        }
    });
}

static void expandButton(UIButton *button) {
    NSInteger token = [objc_getAssociatedObject(button, AntForestButtonCollapseTokenKey) integerValue] + 1;
    objc_setAssociatedObject(button, AntForestButtonCollapseTokenKey, @(token), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (buttonIsCollapsed(button)) setButtonCollapsed(button, NO, YES);
}

static void dockButton(UIButton *button) {
    UIView *view = button.superview;
    BOOL left = button.center.x <= view.bounds.size.width / 2;
    [[NSUserDefaults standardUserDefaults] setBool:left forKey:AntForestButtonSideKey];
    setButtonCollapsed(button, NO, YES);
    saveButtonPosition(button, left);
    scheduleButtonCollapse(button);
}

static void handleButtonPan(id controller, SEL _cmd, UIPanGestureRecognizer *gesture) {
    UIButton *button = (UIButton *)gesture.view;
    UIView *view = button.superview;
    if (!view) return;
    CGPoint translation = [gesture translationInView:view];
    if (buttonIsCollapsed(button)) {
        BOOL inward = buttonIsOnLeft(button) ? translation.x > 10 : translation.x < -10;
        if (inward) {
            expandButton(button);
            [gesture setTranslation:CGPointZero inView:view];
        } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
            scheduleButtonCollapse(button);
        }
        return;
    }
    if (gesture.state == UIGestureRecognizerStateBegan) expandButton(button);
    if (gesture.state == UIGestureRecognizerStateChanged || gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        CGPoint center = CGPointMake(button.center.x + translation.x, button.center.y + translation.y);
        UIEdgeInsets safe = view.safeAreaInsets;
        center.x = MIN(MAX(center.x, safe.left + 24), view.bounds.size.width - safe.right - 24);
        center.y = MIN(MAX(center.y, safe.top + 24), view.bounds.size.height - safe.bottom - 24);
        button.center = center;
        [gesture setTranslation:CGPointZero inView:view];
    }
    if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) dockButton(button);
}

static void addLogButton(UIViewController *controller, BOOL reveal) {
    if (!controller.view) return;
    
    UIWindow *window = controller.view.window;
    if (!window) window = [UIApplication sharedApplication].keyWindow;
    if (!window && [UIApplication sharedApplication].windows.count > 0) {
        window = [UIApplication sharedApplication].windows.firstObject;
    }
    
    // 全局 Window 层级防重：保证全局有且仅有一个叶子按钮
    UIButton *existingButton = nil;
    if (window) {
        existingButton = (UIButton *)[window viewWithTag:AntForestButtonTag];
    }
    if (!existingButton && controller.view) {
        existingButton = (UIButton *)[controller.view viewWithTag:AntForestButtonTag];
    }
    
    if (existingButton) {
        if (reveal) {
            expandButton(existingButton);
            scheduleButtonCollapse(existingButton);
        }
        return;
    }
    
    NSString *clsName = NSStringFromClass(controller.class);
    if (![controller isKindOfClass:NSClassFromString(@"H5WebViewController")] &&
        ![clsName containsString:@"Launcher"] &&
        ![clsName isEqualToString:@"DTViewController"]) {
        return;
    }
    
    UIView *parentView = window ?: controller.view;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tag = AntForestButtonTag;
    button.tintColor = UIColor.whiteColor;
    button.backgroundColor = [UIColor colorWithRed:0.06 green:0.22 blue:0.14 alpha:0.92];
    button.layer.cornerRadius = 24;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.2;
    button.layer.shadowRadius = 8;
    button.frame = CGRectMake(parentView.bounds.size.width - 64, parentView.safeAreaInsets.top + 160, 48, 48);
    button.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
    UIImage *image = [UIImage systemImageNamed:@"leaf.fill"];
    [button setImage:image forState:UIControlStateNormal];
    [parentView addSubview:button];
    [button addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        if (buttonIsCollapsed(button)) { expandButton(button); scheduleButtonCollapse(button); }
        else showLogPanel(button);
    }] forControlEvents:UIControlEventTouchUpInside];
    CGFloat savedX = [[NSUserDefaults standardUserDefaults] floatForKey:AntForestButtonXKey];
    CGFloat savedY = [[NSUserDefaults standardUserDefaults] floatForKey:AntForestButtonYKey];
    if (savedX > 0 && savedY > 0) button.center = CGPointMake(savedX * parentView.bounds.size.width, savedY * parentView.bounds.size.height);
    
    Class targetClass = parentView.class;
    if (!class_getInstanceMethod(targetClass, @selector(antforestHandlePan:))) {
        class_addMethod(targetClass, @selector(antforestHandlePan:), (IMP)handleButtonPan, "v@:@");
    }
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:parentView action:@selector(antforestHandlePan:)];
    [button addGestureRecognizer:pan];
    if (reveal) scheduleButtonCollapse(button);
    else setButtonCollapsed(button, YES, NO);
}

static id unarchiveDataSafe(NSData *data, Class primaryClass) {
    if (!data) return nil;
    NSError *error = nil;
    NSSet *classes = [NSSet setWithArray:@[NSDictionary.class, NSArray.class, NSString.class, NSNumber.class]];
    id obj = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:&error];
    if (!obj) {
        @try {
            obj = [NSKeyedUnarchiver unarchiveObjectWithData:data];
        } @catch (__unused NSException *e) {}
    }
    return [obj isKindOfClass:primaryClass] ? obj : nil;
}

static void initializeManager(void) {
    AntForestManager *manager = [AntForestManager sharedInstance];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSData *bubbles = [defaults objectForKey:@"friendsBubbles"];
    NSData *names = [defaults objectForKey:@"friendsName"];
    NSData *logs = [defaults objectForKey:@"logRecord"];
    NSData *ranks = [defaults objectForKey:@"cachedFriendsRank"];
    manager.friendsBubbles = [unarchiveDataSafe(bubbles, NSDictionary.class) mutableCopy] ?: [NSMutableDictionary dictionary];
    manager.friendsName = [unarchiveDataSafe(names, NSDictionary.class) mutableCopy] ?: [NSMutableDictionary dictionary];
    manager.friendsRank = [unarchiveDataSafe(ranks, NSDictionary.class) mutableCopy] ?: [NSMutableDictionary dictionary];
    manager.logRecord = [unarchiveDataSafe(logs, NSArray.class) mutableCopy] ?: [NSMutableArray array];
    manager.totalCollectedEnergy = [defaults integerForKey:@"totalCollectedEnergy"];
    if (manager.totalCollectedEnergy > 1000000) {
        manager.totalCollectedEnergy = 0;
        [defaults setInteger:0 forKey:@"totalCollectedEnergy"];
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd";
    NSString *today = [formatter stringFromDate:NSDate.date];
    if ([[defaults stringForKey:@"todayCollectedEnergyDate"] isEqualToString:today]) {
        manager.todayCollectedEnergy = [defaults integerForKey:@"todayCollectedEnergy"];
        if (manager.todayCollectedEnergy > 50000) {
            manager.todayCollectedEnergy = 0;
            [defaults setInteger:0 forKey:@"todayCollectedEnergy"];
        }
    } else {
        manager.todayCollectedEnergy = 0;
        [defaults setInteger:0 forKey:@"todayCollectedEnergy"];
        [defaults setObject:today forKey:@"todayCollectedEnergyDate"];
        [defaults synchronize];
    }
    manager.enableAutoCollect = [defaults boolForKey:@"enableAutoCollect"];
    NSInteger savedSpeedMode = [defaults integerForKey:@"collectSpeedMode"];
    manager.collectSpeedMode = (savedSpeedMode >= 0 && savedSpeedMode <= 2) ? savedSpeedMode : 0;
    manager.enableSelfCollect = [defaults objectForKey:@"enableSelfCollect"] ? [defaults boolForKey:@"enableSelfCollect"] : YES;
    manager.enableAutoRain = [defaults objectForKey:@"enableAutoRain"] ? [defaults boolForKey:@"enableAutoRain"] : manager.enableAutoCollect;
    manager.enableAutoEarn = [defaults objectForKey:@"enableAutoEarn"] ? [defaults boolForKey:@"enableAutoEarn"] : YES;
    manager.enableAutoRevive = [defaults objectForKey:@"enableAutoRevive"] ? [defaults boolForKey:@"enableAutoRevive"] : YES;
    manager.enableCleanOcean = [defaults objectForKey:@"enableCleanOcean"] ? [defaults boolForKey:@"enableCleanOcean"] : YES;
    manager.enableAutoOceanTasks = [defaults objectForKey:@"enableAutoOceanTasks"] ? [defaults boolForKey:@"enableAutoOceanTasks"] : YES;
    manager.enableAutoRewardTasks = [defaults objectForKey:@"enableAutoRewardTasks"] ? [defaults boolForKey:@"enableAutoRewardTasks"] : YES;
    manager.rewardTaskStartTime = [defaults stringForKey:@"rewardTaskStartTime"] ?: @"07:00";
    manager.enableAutoAIFish = [defaults objectForKey:@"enableAutoAIFish"] ? [defaults boolForKey:@"enableAutoAIFish"] : YES;
    manager.enableAutoDodoTasks = [defaults objectForKey:@"enableAutoDodoTasks"] ? [defaults boolForKey:@"enableAutoDodoTasks"] : YES;
    manager.enableAutoFarmTasks = [defaults objectForKey:@"enableAutoFarmTasks"] ? [defaults boolForKey:@"enableAutoFarmTasks"] : YES;
    manager.enableAutoGoldenBean = [defaults objectForKey:@"enableAutoGoldenBean"] ? [defaults boolForKey:@"enableAutoGoldenBean"] : YES;
    manager.enableAutoManor = [defaults objectForKey:@"enableAutoManor"] ? [defaults boolForKey:@"enableAutoManor"] : YES;
    manager.enableAutoPatrol = NO;
    manager.enableAutoPatrolNew = [defaults objectForKey:@"enableAutoPatrolNew"] ? [defaults boolForKey:@"enableAutoPatrolNew"] : YES;
    manager.enableAutoEcoLife = [defaults objectForKey:@"enableAutoEcoLife"] ? [defaults boolForKey:@"enableAutoEcoLife"] : YES;
    manager.enableBackgroundLoop = [defaults objectForKey:@"enableBackgroundLoop"] ? [defaults boolForKey:@"enableBackgroundLoop"] : YES;
    manager.enableScheduledCollect = [defaults boolForKey:@"enableScheduledCollect"];
    manager.scheduledTimes = [defaults arrayForKey:@"scheduledCollectTimes"] ?: @[];
    manager.enableAutoWater = [defaults boolForKey:@"enableAutoWater"];
    manager.enableWaterOnLaunch = [defaults boolForKey:@"enableWaterOnLaunch"];
    manager.waterReminderEnabled = [defaults objectForKey:@"waterReminderEnabled"] ? [defaults boolForKey:@"waterReminderEnabled"] : YES;
    NSInteger waterEnergyId = [defaults integerForKey:@"waterEnergyId"];
    manager.waterEnergyId = (waterEnergyId >= 39 && waterEnergyId <= 42) ? waterEnergyId : 39;
    manager.waterFriendIds = [defaults arrayForKey:@"waterFriendIds"] ?: @[];
    manager.energyRainGrantFriends = [defaults arrayForKey:@"energyRainGrantFriends"] ?: @[];
    manager.enableManorHire = [defaults objectForKey:@"enableManorHire"] ? [defaults boolForKey:@"enableManorHire"] : NO;
    manager.manorHireFriendIds = [defaults arrayForKey:@"manorHireFriendIds"] ?: @[];
    manager.waterScheduledTimes = [defaults arrayForKey:@"waterScheduledTimes"] ?: @[];
    manager.collectInterval = MAX(1, [defaults integerForKey:@"backgroundIntervalMinutes"] ?: 5) * 60;
    manager.bridgeProbeHandler = ^{
        probeAndRestoreForestBridge();
    };
    probeAndRestoreForestBridge();
    [manager recordStage:[NSString stringWithFormat:@"诊断 · 初始化：收好友=%d，收自己=%d，任务=%d，循环=%d", manager.enableAutoCollect, manager.enableSelfCollect, [manager hasAnyTaskModuleEnabled], manager.enableBackgroundLoop]];
    if ([manager hasAnyAutomationEnabled] && manager.enableBackgroundLoop) [manager startAutoCollectTimerWithInterval:manager.collectInterval];
    if ([manager hasAnyAutomationEnabled]) [manager startScheduledCollectTimer];
    if (manager.enableAutoWater) [manager startScheduledWaterTimer];
}

static BOOL isSilentTransitTaskURL(NSURL *url) {
    if (!url) return NO;
    NSString *urlStr = [url.absoluteString lowercaseString];
    return [urlStr containsString:@"starlink"] ||
           [urlStr containsString:@"market.m.taobao.com"] ||
           [urlStr containsString:@"taobao.com"] ||
           [urlStr containsString:@"tmall.com"] ||
           [urlStr containsString:@"tb.cn"] ||
           [urlStr containsString:@"wakeup-transit"] ||
           [urlStr containsString:@"taobaoqiandao"] ||
           [urlStr containsString:@"qiandao"] ||
           [urlStr containsString:@"daoliu"];
}

static void portViewDidLoad(id self, SEL _cmd) {
    originalViewDidLoad(self, _cmd);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ initializeManager(); });
    NSURL *url = urlFromController(self);
    NSTimeInterval lastTrigger = [AntForestManager sharedInstance].lastSilentTaskTransitTimestamp;
    BOOL isRecentSilent = (lastTrigger > 0 && [[NSDate date] timeIntervalSince1970] - lastTrigger < 10.0);
    if (isRecentSilent && isSilentTransitTaskURL(url)) {
        if ([self respondsToSelector:@selector(view)]) {
            UIView *v = [self view];
            v.alpha = 0.001;
            v.hidden = YES;
        }
    }
}

static void portViewDidAppear(id self, SEL _cmd, BOOL animated) {
    originalViewDidAppear(self, _cmd, animated);
    [[AFStepSimulator shared] installAvailableHooks];
    NSURL *url = urlFromController(self);
    
    // 静默外链任务（如淘宝签到星链唤端中间页）：在真实端内容器全透明静默加载，并在完成鉴权归因后自动无感关闭
    NSTimeInterval lastTrigger = [AntForestManager sharedInstance].lastSilentTaskTransitTimestamp;
    BOOL isRecentSilent = (lastTrigger > 0 && [[NSDate date] timeIntervalSince1970] - lastTrigger < 10.0);
    if (isRecentSilent && isSilentTransitTaskURL(url)) {
        if ([self respondsToSelector:@selector(view)]) {
            UIView *v = [self view];
            v.alpha = 0.001;
            v.hidden = YES;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([self respondsToSelector:@selector(navigationController)] && [self navigationController]) {
                [[self navigationController] popViewControllerAnimated:NO];
            } else if ([self respondsToSelector:@selector(dismissViewControllerAnimated:completion:)]) {
                [self dismissViewControllerAnimated:NO completion:nil];
            }
        });
        return;
    }

    AntForestManager *manager = [AntForestManager sharedInstance];
#if ENABLE_PROBE_LOGS
    @try {
        NSMutableArray *meta = [NSMutableArray array];
        for (NSString *sel in @[@"appId", @"appID", @"currentAppId", @"appName", @"title", @"defaultTitle"]) {
            SEL s = NSSelectorFromString(sel);
            if ([self respondsToSelector:s]) {
                id val = ((id (*)(id, SEL))objc_msgSend)(self, s);
                if (val) [meta addObject:[NSString stringWithFormat:@"%@=%@", sel, val]];
            }
        }
        BOOL rainHit = isEnergyRain(url, self);
        id wv = [self respondsToSelector:@selector(webView)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(webView)) : findWebViewInController(self);
        NSString *vcLog = [NSString stringWithFormat:@"[VC-APPEAR] cls=%@ isRain=%d autoRain=%d wv=%@ url=%@ meta={%@}",
                           NSStringFromClass([self class]), rainHit, manager.enableAutoRain,
                           wv ? NSStringFromClass([wv class]) : @"nil",
                           url.absoluteString ?: @"nil",
                           [meta componentsJoinedByString:@", "]];
        [manager recordProbeLog:vcLog];
        [manager recordStage:[NSString stringWithFormat:@"🌧 探针·页面出现(%@) isRain=%d", NSStringFromClass([self class]), rainHit]];
        if (wv && !rainHit) {
            SEL evalSel = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
            if ([wv respondsToSelector:evalSel]) {
                static const void *afJsRpcProbeKey = &afJsRpcProbeKey;
                if (!objc_getAssociatedObject(wv, afJsRpcProbeKey)) {
                    objc_setAssociatedObject(wv, afJsRpcProbeKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    NSString *hookJs = @"(()=>{"
                        "if(window.__afRpcHooked)return 'already';"
                        "const install=()=>{"
                            "if(!window.AlipayJSBridge||typeof AlipayJSBridge.call!=='function'||AlipayJSBridge.call.__afH)return false;"
                            "window.__afRpcReqs=window.__afRpcReqs||[];"
                            "const orig=AlipayJSBridge.call;"
                            "const wrapped=function(name,data,cb){"
                                "try{"
                                    "const n=String(name||'');"
                                    "if(n==='rpc'||n==='mtop'||n==='sendMtop'||n==='startApp'){"
                                        "const op=(data&&(data.operationType||data.api||data.appId))||'';"
                                        "const s=JSON.stringify({api:n,op:op,req:data&&data.requestData?data.requestData:data});"
                                        "window.__afRpcReqs.push(s.slice(0,1200));"
                                        "if(window.__afRpcReqs.length>40)window.__afRpcReqs.shift();"
                                    "}"
                                "}catch(_){}"
                                "return orig.apply(this,arguments);"
                            "};"
                            "wrapped.__afH=1;AlipayJSBridge.call=wrapped;window.__afRpcHooked=1;return true;"
                        "};"
                        "if(!install()){const t=setInterval(()=>{if(install())clearInterval(t);},300);setTimeout(()=>clearInterval(t),15000);}"
                        "return 'ok';"
                    "})()";
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(wv, evalSel, hookJs, nil);
                    __weak id weakWV = wv;
                    [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
                        id strongWV = weakWV;
                        if (!strongWV) { [timer invalidate]; return; }
                        NSString *flushJs = @"(()=>{if(!window.__afRpcReqs||!window.__afRpcReqs.length)return '';const a=window.__afRpcReqs.splice(0,20);return JSON.stringify(a);})()";
                        ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(strongWV, evalSel, flushJs, ^(id res, NSError *err) {
                            if (![res isKindOfClass:NSString.class] || ![(NSString *)res length]) return;
                            NSData *d = [(NSString *)res dataUsingEncoding:NSUTF8StringEncoding];
                            NSArray *arr = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                            if (![arr isKindOfClass:NSArray.class]) return;
                            for (NSString *item in arr) {
                                if (![item isKindOfClass:NSString.class]) continue;
                                if ([item containsString:@"remoteLog"] || [item containsString:@"spm"] || [item containsString:@"h5Performance"]) continue;
                                [manager recordProbeLog:[NSString stringWithFormat:@"[JS-RPC] %@", item]];
                                [manager recordStage:[NSString stringWithFormat:@"🎯 探针·JS真实RPC：\n%@", item.length > 600 ? [item substringToIndex:600] : item]];
                            }
                        });
                    }];
                }
            }
        }
    } @catch (NSException *e) {}
#endif
    
    // 第一优先级：能量雨快速判定并彻底返回，绝不执行任何森林首页、巡护、寻宝逻辑
    if (isEnergyRain(url, self)) {
        if (manager.enableAutoRain) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                installEnergyRainCollector(self);
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                installEnergyRainCollector(self);
            });
        }
        addLogButton(self, NO);
        return;
    }

    // 1v1能量挑战 / PK挑战赛子页面隔离保护：绝不绑定或污染森林首页/任务 Bridge，直接返回
    if (isPkOrChallengeURL(url)) {
        manager.lastPkInteractionTime = [[NSDate date] timeIntervalSince1970];
        addLogButton(self, NO);
        return;
    }

    BOOL earnEnergy = isEarnEnergyURL(url);
    BOOL forestHome = isForestHomeURL(url) && !earnEnergy;
    BOOL isSelfHome = isSelfForestHomeURL(url) && !earnEnergy;
    id pageBridge = isSelfHome ? forestBridgeFromController(self) : nil;
    if (pageBridge && manager.jsBridge != pageBridge) {
        manager.jsBridge = pageBridge;
        [manager recordStage:@"诊断 · 已绑定森林首页 H5 Bridge"];
    }
    if (isSelfHome) {
        currentForestHomeController = self;
        if (manager.manorBridge && manager.manorBridge != manager.jsBridge && ![manager isBridgeViewAttachedToWindow:manager.manorBridge]) {
            manager.manorBridge = nil;
        }
        [manager recordStage:[NSString stringWithFormat:@"诊断 · 森林首页出现：桥接=%d", manager.jsBridge != nil]];
    }
    BOOL revealLeaf = isSelfHome && shouldRevealLeafOnNextForestAppearance;
    if (revealLeaf) shouldRevealLeafOnNextForestAppearance = NO;
    if (isSelfHome && (manager.enableWaterOnLaunch || [manager hasAnyAutomationEnabled])) {
        startForestHomeWhenBridgeReady(self);
    } else if (forestHome && !isSelfHome) {
        // 在好友森林页面：严禁运行首页动物收集脉冲，自动扫描并关闭“河姆渡福猪”等动物引导弹窗
        NSArray<NSNumber *> *delays = @[@200, @600, @1200, @2000, @3200];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([d integerValue] * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                dismissFriendAnimalPopup(self);
            });
        }
    }
    if (isPatrolURL(url, self) && manager.enableAutoPatrolNew) {
        manager.monopolyDrawerOpened = NO;
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.monopolyBridge = bridge;
            manager.monopolyH5Url = url.absoluteString;
            [manager recordStage:@"新版保护地：进入保护地界面，已绑定 Bridge"];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [manager queryMonopolyTaskListWithForce:YES];
            if (!manager.monopolyDrawerOpened) {
                [manager openMonopolyTaskPanelOnWebView];
            }
        });
        NSArray<NSNumber *> *delays = @[@800, @1500, @2500, @4000, @6000];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([d integerValue] * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                NSURL *cur = urlFromController(self);
                if (isPatrolURL(cur, self)) {
                    id b = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
                    if (b && [b respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
                        if (manager.monopolyBridge != b) {
                            manager.monopolyBridge = b;
                            manager.monopolyH5Url = cur.absoluteString ?: url.absoluteString;
                            [manager recordStage:@"新版保护地：轮询中成功就绪并绑定 Bridge"];
                        }
                    }
                    [manager queryMonopolyTaskListWithForce:YES];
                    if (!manager.monopolyDrawerOpened) {
                        [manager openMonopolyTaskPanelOnWebView];
                    }
                    installPatrolAutoPilot(self);
                }
            });
        }
    }
    if (earnEnergy && manager.enableAutoEarn) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            installEarnEnergyCollector(self);
        });
    }
    if (isLotteryURL(url) && manager.enableAutoRewardTasks) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.lotteryBridge = bridge;
            manager.lotteryH5Url = url.absoluteString;
        }
        NSLog(@"[AntForestPort] 🎰 进入森林寻宝，已就绪 Bridge: %@", bridge);
        [manager recordStage:@"森林寻宝：进入寻宝界面，已就绪 Bridge，开始拉取寻宝任务与抽奖机会..."];
        NSArray<NSNumber *> *delays = @[@400, @1200, @2500];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([d integerValue] * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                NSURL *cur = urlFromController(self);
                if (isLotteryURL(cur)) {
                    id b = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
                    if (b && [b respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
                        manager.lotteryBridge = b;
                        manager.lotteryH5Url = cur.absoluteString;
                    }
                    [manager queryLotteryTaskListWithForce:YES];
                }
            });
        }
    }
    if (isRewardTaskURL(url) && manager.enableAutoRewardTasks) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.rewardTaskBridge = bridge;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [manager queryVitalityTaskListWithForce:YES];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [manager queryVitalityTaskListWithForce:YES];
        });
    }
    if (isOceanURL(url)) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.oceanBridge = bridge;
            manager.oceanH5Url = url.absoluteString;
        }
        if (manager.enableAutoOceanTasks) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager queryOceanTaskListWithForce:YES];
            });
        }
        if (manager.enableCleanOcean) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager cleanMyOceanThoroughly];
                [manager queryOceanFriendList];
            });
        }
    }
    if (isAIFishURL(url)) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.aiFishBridge = bridge;
            manager.aiFishH5Url = url.absoluteString;
        }
        if (manager.enableAutoAIFish) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager queryAIFishTaskListWithForce:YES];
            });
        }
    }
    if (isDodoURL(url)) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.dodoBridge = bridge;
            manager.dodoH5Url = url.absoluteString;
        }
        if (manager.enableAutoDodoTasks) {
            static NSTimeInterval sLastDodoEntryLogAt = 0;
            NSTimeInterval nowDodoEntry = [[NSDate date] timeIntervalSince1970];
            if (nowDodoEntry - sLastDodoEntryLogAt >= 15.0) {
                sLastDodoEntryLogAt = nowDodoEntry;
                [manager recordStage:@"神奇物种：进入神奇物种，已就绪 Bridge，开始拉取与调度物种任务..."];
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager queryDodoTaskListWithForce:YES];
            });
        }
    }
    if (isGoldenBeanURL(url)) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.goldenBeanBridge = bridge;
            manager.goldenBeanH5Url = url.absoluteString;
        }
        if (manager.enableAutoGoldenBean) {
            static NSTimeInterval sLastGbEntryLogAt = 0;
            NSTimeInterval nowGbEntry = [[NSDate date] timeIntervalSince1970];
            if (nowGbEntry - sLastGbEntryLogAt >= 15.0) {
                sLastGbEntryLogAt = nowGbEntry;
                [manager recordStage:@"金豆夺宝：进入金豆夺宝，已就绪 Bridge，开始自动攒豆与挖矿..."];
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager runGoldenBeanAutomationWithForce:YES];
            });
        }
    }
    if (isFarmURL(url)) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.farmBridge = bridge;
            manager.farmH5Url = url.absoluteString;
        }
        if (manager.enableAutoFarmTasks) {
            NSLog(@"[AntForestPort] 🌾 进入芭芭农场，已就绪 Bridge: %@", bridge);
            [manager recordStage:@"芭芭农场：进入农场，已就绪 Bridge，开始监听与调度任务/肥料..."];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager queryFarmTaskListWithForce:YES];
                [manager openFarmTaskPanelOnWebView];
                [manager claimAllVisibleFarmRewardsOnWebView];
            });
        }
        if (manager.enableAutoGoldenBean) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [manager runGoldenBeanAutomationWithForce:NO];
            });
        }
    }
    if ([AntForestManager isManorURL:url] && manager.enableAutoManor) {
        id bridge = rewardBridgeFromController(self) ?: forestBridgeFromController(self);
        if (bridge && [bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            if (manager.manorBridge != bridge) {
                manager.manorBridge = bridge;
                manager.manorH5Url = url.absoluteString;
                [manager recordStage:@"蚂蚁庄园：进入庄园，已就绪 Bridge，开始自动体检与任务调度..."];
            }
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [manager checkAndRunManorAutomations];
        });
    }
    addLogButton(self, revealLeaf);
}

static BOOL isNoiseProbeLog(NSString *log) {
    if (!log) return YES;
    if ([log containsString:@"deliverByPageId"] ||
        [log containsString:@"ANTFOREST_GAME_CENTER_FLOW"] ||
        [log containsString:@"offlineResources"] ||
        [log containsString:@"manifest.json"] ||
        [log containsString:@"runtime."] ||
        [log containsString:@"all_vendor."] ||
        [log containsString:@"galacean_downgrade"] ||
        [log containsString:@"signInWarmCopyConfig"] ||
        [log containsString:@"swiper.min"] ||
        [log containsString:@"dataPrefetch"] ||
        [log containsString:@"contactsDicArray"] ||
        [log containsString:@"recentApps"] ||
        [log containsString:@"systemMemoryLevel"] ||
        [log containsString:@"screenReaderEnabled"] ||
        [log containsString:@"SHOULDUSENEWTOUCHEVENT"] ||
        [log containsString:@"\"safeArea\""] ||
        [log containsString:@"queryFriendHomePage"] ||
        [log containsString:@"setAPDataStorage"] ||
        [log containsString:@"getAPDataStorage"] ||
        [log containsString:@"batchQuerySendTreeItems"] ||
        [log containsString:@"querySendTreeFriendList"]) {
        return YES;
    }
    return NO;
}

static inline BOOL isRelevantPluginURL(NSString *urlStr) {
    if (!urlStr.length) return NO;
    NSString *u = [urlStr lowercaseString];
    return [u containsString:@"forest"] || [u containsString:@"orchard"] || [u containsString:@"farm"] ||
           [u containsString:@"ocean"] || [u containsString:@"aifish"] || [u containsString:@"patrol"] ||
           [u containsString:@"monopoly"] || [u containsString:@"lottery"] || [u containsString:@"draw"] ||
           [u containsString:@"vitality"] || [u containsString:@"antisle"] || [u containsString:@"hsdwy"] ||
           [u containsString:@"manor"] || [u containsString:@"antfarm"] || [u containsString:@"66666674"] || [u containsString:@"2017090512380701"] ||
           [u containsString:@"180020010001247580"] ||
           [u containsString:@"180020010001263018"] || [u containsString:@"180020010001279274"] ||
           [u containsString:@"180020010001290531"] || [u containsString:@"180020010001293606"] ||
           [u containsString:@"2060090000398301"] ||
           [u containsString:@"2021003115672468"];
}

#ifndef ENABLE_PROBE_LOGS
#define ENABLE_PROBE_LOGS 0
#endif
#define AFProbeLog(...) do { if (ENABLE_PROBE_LOGS) NSLog(__VA_ARGS__); } while(0)

static const void *PortRPCOriginalIMPKey = &PortRPCOriginalIMPKey;
static id portCallRPC(id self, SEL _cmd, id rpcConfig, id completeBlock) {
    @try {
        NSString *str = nil;
        if ([rpcConfig isKindOfClass:NSString.class]) str = rpcConfig;
        else if ([NSJSONSerialization isValidJSONObject:rpcConfig]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:rpcConfig options:0 error:nil];
            if (d) str = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        }
        if (!str) str = [rpcConfig description];
        
        NSString *opType = nil;
        id reqDataObj = nil;
        if ([rpcConfig isKindOfClass:NSDictionary.class]) {
            opType = rpcConfig[@"operationType"];
            reqDataObj = rpcConfig[@"requestData"];
        } else {
            @try {
                id val = [rpcConfig valueForKey:@"operationType"];
                if ([val isKindOfClass:NSString.class]) opType = val;
            } @catch (NSException *e) {}
            @try {
                reqDataObj = [rpcConfig valueForKey:@"requestData"];
            } @catch (NSException *e) {}
        }
        
        NSString *reqDataStr = nil;
        if ([NSJSONSerialization isValidJSONObject:reqDataObj]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:reqDataObj options:0 error:nil];
            if (d) reqDataStr = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        } else if (reqDataObj) {
            reqDataStr = [reqDataObj description];
        }
        
        if (opType.length && reqDataStr.length && (!str.length || [str containsString:@"<"])) {
            str = [NSString stringWithFormat:@"{\"operationType\":\"%@\",\"requestData\":%@}", opType, reqDataStr];
        }
        
#if ENABLE_PROBE_LOGS
        if (str.length && !isNoiseProbeLog(str)) {
            AFProbeLog(@"\n🔍 [PatrolProbe-RPC-REQ]\n📦 %@", str);
            [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[RPC-REQ] %@", str]];
            
            NSString *preview = (reqDataStr ?: str);
            if (preview.length > 500) preview = [preview substringToIndex:500];
            [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·请求方法：%@\n入参：%@", opType ?: @"-", preview]];
        }
#endif
    } @catch (NSException *e) {}
    
    IMP original = NULL;
    for (Class cls = object_getClass(self); cls && !original; cls = class_getSuperclass(cls)) {
        original = [objc_getAssociatedObject(cls, PortRPCOriginalIMPKey) pointerValue];
    }
    if (original) {
        return ((id (*)(id, SEL, id, id))original)(self, _cmd, rpcConfig, completeBlock);
    }
    return nil;
}

static BOOL hookRPCProbeMethod(Class cls) {
#if !ENABLE_PROBE_LOGS
    return NO;
#else
    SEL selector = @selector(callRPC:completeBlock:);
    unsigned int methodCount = 0;
    Method *methods = class_copyMethodList(cls, &methodCount);
    Method target = NULL;
    for (unsigned int i = 0; i < methodCount; i++) {
        if (method_getName(methods[i]) == selector) { target = methods[i]; break; }
    }
    if (!target || method_getImplementation(target) == (IMP)portCallRPC) {
        if (methods) free(methods);
        return NO;
    }
    IMP original = method_getImplementation(target);
    objc_setAssociatedObject(cls, PortRPCOriginalIMPKey, [NSValue valueWithPointer:original], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    method_setImplementation(target, (IMP)portCallRPC);
    if (methods) free(methods);
    return YES;
#endif
}

static NSString *gLastRpcOperationType = nil;
static void (*originalDoFlushMessageQueue)(id, SEL, id, id);
static void portDoFlushMessageQueue(id self, SEL _cmd, id msg, id url) {
    @try {
        NSString *urlStr = [url isKindOfClass:NSString.class] ? url : ([url respondsToSelector:@selector(absoluteString)] ? [url absoluteString] : @"");
        NSString *msgStr = nil;
        if ([msg isKindOfClass:NSString.class]) {
            msgStr = msg;
        } else if ([NSJSONSerialization isValidJSONObject:msg]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:0 error:nil];
            if (d) msgStr = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        }
        if (!msgStr) msgStr = [msg description];
        
        if (msgStr.length) {
            static NSRegularExpression *opRegex = nil;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                opRegex = [NSRegularExpression regularExpressionWithPattern:@"\"operationType\"\\s*:\\s*\"([^\"]+)\"" options:0 error:nil];
            });
            NSTextCheckingResult *match = [opRegex firstMatchInString:msgStr options:0 range:NSMakeRange(0, msgStr.length)];
            if (match && match.numberOfRanges > 1) {
                NSString *extractedOp = [msgStr substringWithRange:[match rangeAtIndex:1]];
                if (extractedOp.length) {
                    gLastRpcOperationType = [extractedOp copy];
                    [AntForestManager sharedInstance].lastRpcOperationType = [extractedOp copy];
                    if (isStrictPkOperationName(extractedOp)) {
                        [AntForestManager sharedInstance].lastPkInteractionTime = [[NSDate date] timeIntervalSince1970];
                    }
                }
            }
            
            // 神奇海洋：精准捕获正在清理的海域目标用户ID（好友海域 vs 个人海域）
            if ([msgStr containsString:@"cleanFriendOcean"] || [msgStr containsString:@"cleanedUserId"]) {
                static NSRegularExpression *userRegex = nil;
                static dispatch_once_t uToken;
                dispatch_once(&uToken, ^{
                    userRegex = [NSRegularExpression regularExpressionWithPattern:@"\"(?:cleanedUserId|userId)\"\\s*:\\s*\"([^\"]+)\"" options:0 error:nil];
                });
                NSTextCheckingResult *uMatch = [userRegex firstMatchInString:msgStr options:0 range:NSMakeRange(0, msgStr.length)];
                NSString *u = (uMatch && uMatch.numberOfRanges > 1) ? [msgStr substringWithRange:[uMatch rangeAtIndex:1]] : nil;
                if (!u.length || [u isEqualToString:[AntForestManager sharedInstance].myUserId]) {
                    static NSRegularExpression *urlUserRegex = nil;
                    static dispatch_once_t urlUToken;
                    dispatch_once(&urlUToken, ^{
                        urlUserRegex = [NSRegularExpression regularExpressionWithPattern:@"[?&]userId=([^&#]+)" options:0 error:nil];
                    });
                    NSTextCheckingResult *urlMatch = [urlUserRegex firstMatchInString:urlStr options:0 range:NSMakeRange(0, urlStr.length)];
                    if (urlMatch && urlMatch.numberOfRanges > 1) {
                        NSString *urlUid = [urlStr substringWithRange:[urlMatch rangeAtIndex:1]];
                        if (urlUid.length && ![urlUid isEqualToString:[AntForestManager sharedInstance].myUserId]) {
                            u = urlUid;
                        }
                    }
                }
                if (u.length) {
                    [AntForestManager sharedInstance].lastCleanedOceanUserId = u;
                }
            } else if ([msgStr containsString:@"cleanOcean"]) {
                NSString *u = nil;
                if ([urlStr containsString:@"userId="]) {
                    static NSRegularExpression *urlUserRegex = nil;
                    static dispatch_once_t urlUToken;
                    dispatch_once(&urlUToken, ^{
                        urlUserRegex = [NSRegularExpression regularExpressionWithPattern:@"[?&]userId=([^&#]+)" options:0 error:nil];
                    });
                    NSTextCheckingResult *urlMatch = [urlUserRegex firstMatchInString:urlStr options:0 range:NSMakeRange(0, urlStr.length)];
                    if (urlMatch && urlMatch.numberOfRanges > 1) {
                        NSString *urlUid = [urlStr substringWithRange:[urlMatch rangeAtIndex:1]];
                        if (urlUid.length && ![urlUid isEqualToString:[AntForestManager sharedInstance].myUserId]) {
                            u = urlUid;
                        }
                    }
                }
                if (u.length) {
                    [AntForestManager sharedInstance].lastCleanedOceanUserId = u;
                } else {
                    [AntForestManager sharedInstance].lastCleanedOceanUserId = [AntForestManager sharedInstance].myUserId;
                }
            }
        }
        
#if ENABLE_PROBE_LOGS
        if (msgStr.length && !isNoiseProbeLog(msgStr)) {
            AFProbeLog(@"\n🔍 [PatrolProbe-REQ]\n📍 URL: %@\n📦 Request: %@\n", urlStr, msgStr);
            [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[REQ] URL: %@\nData: %@", urlStr, msgStr]];
            
            NSString *preview = msgStr.length > 500 ? [msgStr substringToIndex:500] : msgStr;
            [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·JSBridge调用：\n%@", preview]];
        }
#endif
    } @catch (NSException *e) {}
    
    if (originalDoFlushMessageQueue) {
        originalDoFlushMessageQueue(self, _cmd, msg, url);
    }
}

#if ENABLE_PROBE_LOGS
static void (*originalCallJsApiFull)(id, SEL, id, id, id, unsigned long long, BOOL, id);
static void (*originalCallJsApiShort)(id, SEL, id, id, id, id);
static void (*originalFlushMsgWithUrl)(id, SEL, id, id);
static void (*originalDispatchMessage)(id, SEL, id);
static BOOL (*originalDispatchFastMode)(id, SEL, id, id);
static id (*originalDTRpcExecuteOp)(id, SEL, id);

static NSString *probeJsonString(id obj, NSUInteger maxLen) {
    if (!obj) return @"";
    NSString *s = nil;
    @try {
        if ([obj isKindOfClass:NSString.class]) {
            s = obj;
        } else if ([NSJSONSerialization isValidJSONObject:obj]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
            if (d) s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        }
        if (!s) s = [obj description] ?: @"";
    } @catch (NSException *e) {
        s = @"";
    }
    if (maxLen > 0 && s.length > maxLen) {
        return [NSString stringWithFormat:@"%@...<len=%lu>", [s substringToIndex:maxLen], (unsigned long)s.length];
    }
    return s;
}

static void logProbeJsApiCall(id apiName, id url, id data) {
    @try {
        NSString *api = [apiName isKindOfClass:NSString.class] ? apiName : [apiName description];
        if (!api.length) return;
        NSString *lower = api.lowercaseString;
        BOOL interesting = [lower isEqualToString:@"rpc"] ||
                           [lower containsString:@"mtop"] ||
                           [lower isEqualToString:@"startapp"] ||
                           [lower isEqualToString:@"pushwindow"] ||
                           [lower containsString:@"task"] ||
                           [lower containsString:@"exchange"] ||
                           [lower containsString:@"oasis"] ||
                           [lower containsString:@"forest"];
        if (!interesting) return;
        NSString *dataStr = probeJsonString(data, 1200);
        if (dataStr.length && isNoiseProbeLog(dataStr)) return;
        NSString *urlStr = [url isKindOfClass:NSString.class] ? url : ([url respondsToSelector:@selector(absoluteString)] ? [url absoluteString] : @"");
        [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[JSAPI:%@] url=%@ data=%@", api, urlStr ?: @"", dataStr]];
        [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·H5真实请求[%@]：\n%@", api, dataStr]];
    } @catch (NSException *e) {}
}

static void portCallJsApiFull(id self, SEL _cmd, id apiName, id url, id data, unsigned long long callFrom, BOOL disableCheck, id cb) {
    logProbeJsApiCall(apiName, url, data);
    if (originalCallJsApiFull) {
        originalCallJsApiFull(self, _cmd, apiName, url, data, callFrom, disableCheck, cb);
    }
}

static void portCallJsApiShort(id self, SEL _cmd, id apiName, id url, id data, id cb) {
    logProbeJsApiCall(apiName, url, data);
    if (originalCallJsApiShort) {
        originalCallJsApiShort(self, _cmd, apiName, url, data, cb);
    }
}

static void portFlushMsgWithUrl(id self, SEL _cmd, id msg, id url) {
    @try {
        NSString *s = probeJsonString(msg, 1200);
        if (s.length && ([s containsString:@"operationType"] || [s containsString:@"startApp"] || [s containsString:@"mtop"]) && !isNoiseProbeLog(s)) {
            [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[FLUSH-MSG] %@", s]];
            [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·H5消息请求：\n%@", s]];
        }
    } @catch (NSException *e) {}
    if (originalFlushMsgWithUrl) {
        originalFlushMsgWithUrl(self, _cmd, msg, url);
    }
}

static void portDispatchMessage(id self, SEL _cmd, id msg) {
    @try {
        NSString *s = probeJsonString(msg, 1200);
        if (s.length && ([s containsString:@"operationType"] || [s containsString:@"startApp"] || [s containsString:@"mtop"]) && !isNoiseProbeLog(s)) {
            [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[DISPATCH] %@", s]];
            [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·Dispatch请求：\n%@", s]];
        }
    } @catch (NSException *e) {}
    if (originalDispatchMessage) {
        originalDispatchMessage(self, _cmd, msg);
    }
}

static BOOL portDispatchFastMode(id self, SEL _cmd, id event, id cb) {
    @try {
        NSString *s = probeJsonString(event, 1200);
        if (s.length && ([s containsString:@"operationType"] || [s containsString:@"rpc"] || [s containsString:@"startApp"]) && !isNoiseProbeLog(s)) {
            [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[FAST] %@", s]];
            [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·Fast请求：\n%@", s]];
        }
    } @catch (NSException *e) {}
    return originalDispatchFastMode ? originalDispatchFastMode(self, _cmd, event, cb) : NO;
}

static id portDTRpcExecuteOp(id self, SEL _cmd, id op) {
    @try {
        id method = nil;
        id params = nil;
        @try { method = [op valueForKey:@"method"]; } @catch (NSException *e) {}
        @try { params = [op valueForKey:@"params"]; } @catch (NSException *e) {}
        NSString *opType = nil;
        if (method) {
            @try { opType = [method valueForKey:@"operationType"]; } @catch (NSException *e) {}
        }
        if (!opType.length) {
            @try { opType = [op valueForKey:@"operationType"]; } @catch (NSException *e) {}
        }
        if ([opType isKindOfClass:NSString.class] && opType.length && !isNoiseProbeLog(opType)) {
            NSString *lower = opType.lowercaseString;
            BOOL isForestRelated = [lower containsString:@"forest"] ||
                                   [lower containsString:@"antiep"] ||
                                   [lower containsString:@"ocean"] ||
                                   [lower containsString:@"oasis"] ||
                                   [lower containsString:@"lvzhou"] ||
                                   [lower containsString:@"draw"] ||
                                   [lower containsString:@"lottery"] ||
                                   [lower containsString:@"vitality"] ||
                                   [lower containsString:@"exchange"] ||
                                   [lower containsString:@"task"] ||
                                   [lower containsString:@"dodo"] ||
                                   [lower containsString:@"monopoly"] ||
                                   [lower containsString:@"green"] ||
                                   [lower containsString:@"farm"] ||
                                   [lower containsString:@"orchard"] ||
                                   [lower containsString:@"manor"] ||
                                   [lower containsString:@"park"];
            if (isForestRelated) {
                NSString *pStr = probeJsonString(params, 1200);
                [[AntForestManager sharedInstance] recordProbeLog:[NSString stringWithFormat:@"[DTRPC-REQ] op=%@ params=%@", opType, pStr]];
                [[AntForestManager sharedInstance] recordStage:[NSString stringWithFormat:@"🎯 探针·底层RPC请求：%@\n入参：%@", opType, pStr]];
            }
        }
    } @catch (NSException *e) {}
    return originalDTRpcExecuteOp ? originalDTRpcExecuteOp(self, _cmd, op) : nil;
}
#endif

static id portTransformResponseData(id self, SEL _cmd, id value) {
    id controller = forestControllerForBridge(self);
    AntForestManager *manager = [AntForestManager sharedInstance];
    NSURL *ctrlUrl = [controller respondsToSelector:@selector(url)] ? [controller url] : nil;
    if (!ctrlUrl) {
        NSString *bridgeUrlStr = [manager effectiveUrlForBridge:self];
        if (bridgeUrlStr.length) ctrlUrl = [NSURL URLWithString:bridgeUrlStr];
    }
#if ENABLE_PROBE_LOGS
    @try {
        NSString *resStr = nil;
        if ([NSJSONSerialization isValidJSONObject:value]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
            if (d) resStr = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        }
        if (!resStr) resStr = [value description];
        
        if (resStr.length && !isNoiseProbeLog(resStr)) {
            BOOL dbgRain = isEnergyRain(ctrlUrl, controller);
            NSString *compactRes = resStr.length > 1800 ? [NSString stringWithFormat:@"%@...<len=%lu>", [resStr substringToIndex:1800], (unsigned long)resStr.length] : resStr;
            [manager recordProbeLog:[NSString stringWithFormat:@"[RES] ctrl=%@ isRain=%d url=%@ data=%@",
                                     controller ? NSStringFromClass([controller class]) : @"nil",
                                     dbgRain,
                                     ctrlUrl.absoluteString ?: @"nil",
                                     compactRes]];
            
            NSString *preview = resStr.length > 500 ? [resStr substringToIndex:500] : resStr;
            [manager recordStage:[NSString stringWithFormat:@"🎯 探针·服务端RPC回包(isRain=%d)：\n%@", dbgRain, preview]];
            if ([value isKindOfClass:NSDictionary.class]) {
                NSDictionary *playInfo = [value[@"taskTriggerPlayInfo"] isKindOfClass:NSDictionary.class] ? value[@"taskTriggerPlayInfo"] : nil;
                NSArray *tList = [playInfo[@"taskList"] isKindOfClass:NSArray.class] ? playInfo[@"taskList"] : nil;
                if (tList.count) {
                    NSMutableArray *lines = [NSMutableArray array];
                    for (NSDictionary *t in tList) {
                        if (![t isKindOfClass:NSDictionary.class]) continue;
                        NSString *sc = t[@"sceneCode"] ?: @"-";
                        NSString *tt = t[@"taskType"] ?: @"-";
                        NSString *st = t[@"taskStatus"] ?: @"-";
                        NSString *ti = t[@"title"] ?: t[@"taskTitle"] ?: (t[@"bizInfo"] ? @"(biz)" : @"-");
                        [lines addObject:[NSString stringWithFormat:@"%@|%@|%@|%@", sc, tt, st, ti]];
                    }
                    NSString *summary = [NSString stringWithFormat:@"[LEYUAN-TASKS count=%lu] %@", (unsigned long)tList.count, [lines componentsJoinedByString:@" ; "]];
                    [manager recordProbeLog:summary];
                    [manager recordStage:[NSString stringWithFormat:@"🌴 探针·绿洲乐园任务列表(%lu项)：\n%@", (unsigned long)tList.count, [lines componentsJoinedByString:@"\n"]]];
                }
            }
        }
    } @catch (NSException *e) {}
#endif
    if (isEnergyRain(ctrlUrl, controller)) {
        if (originalTransformResponseData) {
            return originalTransformResponseData(self, _cmd, value);
        }
        return value;
    }

    NSDictionary *dict = [value isKindOfClass:NSDictionary.class] ? value : nil;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;

    // 0. 1v1能量挑战 (pvpHome.html) / PK排位赛独立子页面绝对隔离保护：
    // 该页面初始化时会并发请求 queryPvpHomeInfo 与 com.alipay.antiep.listTask(ANTFOREST_VITALITY_TASK)，
    // 若不隔离会导致插件将 pvpHome.html 的 Bridge 误绑为 rewardTaskBridge/jsBridge 并在其上狂发森林任务 RPC，导致卡在“稍等片刻...”！
    if (ctrlUrl && isPkOrChallengeURL(ctrlUrl)) {
        manager.lastPkInteractionTime = [[NSDate date] timeIntervalSince1970];
        if (manager.rewardTaskBridge == self) {
            manager.rewardTaskBridge = manager.jsBridge;
        }
        if (originalTransformResponseData) {
            return originalTransformResponseData(self, _cmd, value);
        }
        return value;
    }

    // 1. URL与Bridge上下文特征探测
    BOOL isForestByUrl = ctrlUrl && isForestHomeURL(ctrlUrl);
    BOOL isKnownForestBridge = (manager.jsBridge == self);
    BOOL isManorByUrl = ctrlUrl && [AntForestManager isManorURL:ctrlUrl];
    BOOL isGoldenBeanByUrl = ctrlUrl && isGoldenBeanURL(ctrlUrl);
    BOOL isFarmByUrl = !isGoldenBeanByUrl && ctrlUrl && isFarmURL(ctrlUrl);

    // 森林首页绝对优先保护：若是森林首页URL或已绑定的森林首页Bridge（且未发生向庄园/农场的明确跳转），100%锁定为森林，绝不被农场/庄园判定截胡！
    BOOL isForest = NO;
    if (isForestByUrl || (isKnownForestBridge && !isManorByUrl && !isFarmByUrl && !isGoldenBeanByUrl) || isForestResponse(value)) {
        if (!isManorByUrl && !isFarmByUrl && !isGoldenBeanByUrl) {
            isForest = YES;
        }
    }

    BOOL isManor = NO;
    BOOL isFarmResp = NO;

    if (isForest) {
        if (manager.manorBridge == self) manager.manorBridge = nil;
        if (manager.farmBridge == self) manager.farmBridge = nil;
        if (manager.oceanBridge == self) manager.oceanBridge = nil;
    } else if (isGoldenBeanByUrl) {
        if (manager.farmBridge == self) manager.farmBridge = nil;
        if (manager.manorBridge == self) manager.manorBridge = nil;
        if (self != manager.jsBridge && [self respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            manager.goldenBeanBridge = self;
            manager.goldenBeanH5Url = ctrlUrl.absoluteString;
        }
    } else {
        // 仅在明确不是森林的场景下，才判定庄园与农场
        BOOL isManorByData = [AntForestManager isManorResponse:value];
        isManor = isManorByUrl || isManorByData || (manager.manorBridge == self);

        BOOL isFarmByData = (resData[@"manureFactory"] || dict[@"manureFactory"] ||
                             resData[@"signTaskInfo"] || dict[@"signTaskInfo"] ||
                             resData[@"balloonCooper"] || dict[@"balloonCooper"] ||
                             resData[@"helpFarmChannelConfig"] || dict[@"helpFarmChannelConfig"] ||
                             resData[@"subplotsActivityList"] || dict[@"subplotsActivityList"] ||
                             resData[@"indexDeliveryList"] || dict[@"indexDeliveryList"] ||
                             ((isFarmByUrl || manager.farmBridge == self) && (resData[@"taskList"] || dict[@"taskList"] || resData[@"limitedTimeChallenge"] || dict[@"limitedTimeChallenge"])));
        isFarmResp = !isManor && (isFarmByUrl || isFarmByData || (manager.farmBridge == self));

        if (isFarmResp) {
            if (manager.manorBridge == self) manager.manorBridge = nil;
        } else if (isManor) {
            if (manager.farmBridge == self) manager.farmBridge = nil;
        }
    }

    if (isForest) {
        if (ctrlUrl && isSelfForestHomeURL(ctrlUrl)) {
            if (manager.jsBridge != self) {
                manager.jsBridge = self;
                [manager recordStage:@"诊断 · 已绑定森林首页 H5 Bridge"];
            }
        }
    }
    if ([self respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
        if (isFarmResp) {
            BOOL isFirstBind = (manager.farmBridge != self);
            if (isFirstBind) {
                manager.farmBridge = self;
                [manager recordStage:@"芭芭农场 · 已绑定农场 H5 Bridge"];
                if (manager.enableAutoFarmTasks) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                        [manager queryFarmTaskList];
                        [manager openFarmTaskPanelOnWebView];
                        [manager claimAllVisibleFarmRewardsOnWebView];
                    });
                }
                if (manager.enableAutoGoldenBean) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                        [manager runGoldenBeanAutomationWithForce:NO];
                    });
                }
            }
            NSString *gbCbId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
            BOOL isGbTaskListPayload = NO;
            NSArray *gbProbeArr = [resData[@"taskList"] isKindOfClass:NSArray.class] ? resData[@"taskList"] : ([dict[@"taskList"] isKindOfClass:NSArray.class] ? dict[@"taskList"] : nil);
            for (id gObj in gbProbeArr) {
                if (![gObj isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *gd = (NSDictionary *)gObj;
                NSString *gSc = [gd[@"sceneCode"] isKindOfClass:NSString.class] ? gd[@"sceneCode"] : @"";
                NSString *gTid = [gd[@"taskId"] isKindOfClass:NSString.class] ? gd[@"taskId"] : ([gd[@"taskType"] isKindOfClass:NSString.class] ? gd[@"taskType"] : @"");
                if ([gSc containsString:@"GOLDEN_BEAN"] || [gSc containsString:@"GOLDENBEAN"] ||
                    [gTid hasPrefix:@"GOLDEN_BEAN"] || [gTid hasPrefix:@"GOLDENBEAN_"] ||
                    [gTid hasPrefix:@"ZHIMA_"] || [gTid hasPrefix:@"XLIGHT_MIXED_"] ||
                    [gTid isEqualToString:@"MANURE_EXCHANGE"]) {
                    isGbTaskListPayload = YES;
                    break;
                }
            }
            BOOL isGbPayload = [gbCbId hasPrefix:@"rpc_af_gb_"] ||
                               isGbTaskListPayload ||
                               resData[@"jarInfo"] != nil ||
                               resData[@"minerInfo"] != nil ||
                               resData[@"fortuneDrawInfo"] != nil ||
                               resData[@"manureExchangeInfo"] != nil ||
                               resData[@"floatingBeans"] != nil ||
                               resData[@"marketingPopupTask"] != nil ||
                               (resData[@"currentLevel"] != nil && resData[@"taskProgress"] != nil);
            if (!isGbPayload) {
                [manager handleFarmResponse:dict ?: resData];
            }
        }
        if (isManor && manager.enableAutoManor) {
            // ManorProbe-RPC-REQ: 庄园自动化由 handleManorResponse 与静默 RPC 驱动
            BOOL isFirstBind = (manager.manorBridge != self);
            if (isFirstBind) {
                manager.manorBridge = self;
                [manager recordStage:@"蚂蚁庄园 · 已绑定庄园 H5 Bridge"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    [manager checkAndRunManorAutomations];
                });
            }
            [manager handleManorResponse:dict ?: resData];
        }
        if (ctrlUrl && isDodoURL(ctrlUrl) && self != manager.jsBridge) {
            if (manager.dodoBridge != self) {
                manager.dodoBridge = self;
                manager.dodoH5Url = ctrlUrl.absoluteString;
                static NSTimeInterval sLastDodoBindLogAt = 0;
                NSTimeInterval nowBind = [[NSDate date] timeIntervalSince1970];
                if (nowBind - sLastDodoBindLogAt >= 15.0) {
                    sLastDodoBindLogAt = nowBind;
                    [manager recordStage:@"神奇物种 · 已绑定物种 H5 Bridge"];
                }
            }
        }
        BOOL isOceanResp = !isForest && self != manager.jsBridge && (isOceanURL(ctrlUrl) || (ctrlUrl && [ctrlUrl.absoluteString containsString:@"2021003115672468"]));
        if (isOceanResp && (resData[@"antOceanTaskVOList"] || [dict[@"antOceanTaskVOList"] isKindOfClass:NSArray.class] || [gLastRpcOperationType containsString:@"antocean"])) {
            if (manager.oceanBridge != self) {
                manager.oceanBridge = self;
                [manager recordStage:@"神奇海洋 · 已绑定海洋 H5 Bridge"];
            }
        }
        BOOL isMonopolyRpcResp = (gLastRpcOperationType.length && ([gLastRpcOperationType containsString:@"monopoly"] || [gLastRpcOperationType containsString:@"antisle"] || [gLastRpcOperationType containsString:@"hsdwy"]));
        BOOL hasMonopolyData = resData[@"usingCreatureInfo"] || dict[@"usingCreatureInfo"] || resData[@"creatureCode"] || dict[@"creatureCode"] || resData[@"monopoly"] || dict[@"monopoly"] || resData[@"totalDiceCount"] || dict[@"totalDiceCount"] || resData[@"diceCount"] || dict[@"diceCount"];
        if ((isMonopolyRpcResp || hasMonopolyData) && manager.enableAutoPatrolNew && self != manager.jsBridge) {
            BOOL isFirstBind = (manager.monopolyBridge != self);
            if (isFirstBind) {
                manager.monopolyBridge = self;
                [manager recordStage:@"新版保护地 · 已绑定大富翁 H5 Bridge (RPC响应)"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    [manager queryMonopolyTaskListWithForce:YES];
                    if (!manager.monopolyDrawerOpened) {
                        [manager openMonopolyTaskPanelOnWebView];
                    }
                });
            }
        }
        NSArray *taskInfoList = [resData[@"taskInfoList"] isKindOfClass:NSArray.class] ? resData[@"taskInfoList"] : ([dict[@"taskInfoList"] isKindOfClass:NSArray.class] ? dict[@"taskInfoList"] : nil);
        if (resData[@"forestTasksNew"] || taskInfoList || resData[@"drawAsset"] || resData[@"drawEntranceVO"] || resData[@"drawActivity"] || resData[@"drawPrize"] || resData[@"drawPrizes"]) {
            BOOL isMonopoly = (manager.monopolyBridge == self);
            BOOL isAIFish = (manager.aiFishBridge == self && self != manager.jsBridge);
            BOOL isOcean = (manager.oceanBridge == self);
            BOOL isFarm = (manager.farmBridge == self);
            BOOL isLottery = (manager.lotteryBridge == self);
            for (id t in taskInfoList) {
                if ([t isKindOfClass:NSDictionary.class]) {
                    NSString *sc = t[@"taskBaseInfo"][@"sceneCode"];
                    if ([sc containsString:@"MONOPOLY"] || [sc containsString:@"HSDWY"]) {
                        isMonopoly = YES;
                    } else if ([sc containsString:@"AIFISH"]) {
                        if (!isForest && self != manager.jsBridge) {
                            isAIFish = YES;
                        }
                    } else if ([sc containsString:@"OCEAN"]) {
                        isOcean = YES;
                    } else if ([sc containsString:@"FARM"] || [sc containsString:@"ORCHARD"] || [sc isEqualToString:@"10021"] || [sc isEqualToString:@"3646"] || [sc hasPrefix:@"BABA_"]) {
                        if (!isManor) {
                            isFarm = YES;
                        }
                    } else if ([sc containsString:@"DRAW"] || [sc containsString:@"LOTTERY"]) {
                        isLottery = YES;
                    }
                }
            }
            NSDictionary *peDrawAct = [resData[@"drawActivity"] isKindOfClass:NSDictionary.class] ? resData[@"drawActivity"] : nil;
            NSString *peDrawScene = [peDrawAct[@"sceneCode"] isKindOfClass:NSString.class] ? peDrawAct[@"sceneCode"] : @"";
            BOOL isNonForestDraw = isFarm || isManor ||
                                   [peDrawScene containsString:@"ORCHARD"] ||
                                   [peDrawScene containsString:@"ANTFARM"] ||
                                   [peDrawScene containsString:@"FARM"] ||
                                   [peDrawScene containsString:@"MANOR"];
            if (!isNonForestDraw && (resData[@"drawAsset"] || resData[@"drawEntranceVO"] || resData[@"drawActivity"] || resData[@"drawPrize"] || resData[@"drawPrizes"])) {
                if ([peDrawScene containsString:@"ANTFOREST"] || isLotteryURL(ctrlUrl)) {
                    isLottery = YES;
                }
            }
            if (isMonopoly) {
                BOOL isFirstBind = (manager.monopolyBridge != self);
                manager.monopolyBridge = self;
                if (isFirstBind) {
                    [manager recordStage:@"新版保护地 · 已绑定大富翁 H5 Bridge (任务列表)"];
                }
                manager.monopolyDrawerOpened = YES;
            }
            if (isAIFish && !isForest && self != manager.jsBridge) {
                manager.aiFishBridge = self;
            }
            if (isOcean && !isForest && self != manager.jsBridge) {
                manager.oceanBridge = self;
            }
            if (isFarm && !isManor && !isForest) {
                manager.farmBridge = self;
            }
            if (isLottery && !isFarm && !isManor && !isForest && self != manager.jsBridge) {
                manager.lotteryBridge = self;
            }
            if (!isMonopoly && !isAIFish && !isOcean && !isFarm && !isLottery && !isManor) {
                if (!ctrlUrl || isSelfForestHomeURL(ctrlUrl) || isRewardTaskURL(ctrlUrl)) {
                    if (manager.rewardTaskBridge != self) {
                        manager.rewardTaskBridge = self;
                    }
                }
            }
        }
    }
    @try {
        if (!isManor) {
            [manager matchFriendIdAndBubbles:value];
        }
        if (manager.enableSelfCollect && isMyHomeResponse(value, manager)) {
            manager.lastPkInteractionTime = 0;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(700 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{ tryAutoCollectWaterGift(); });
        }
    } @catch (NSException *e) {
        NSLog(@"[AntForestPort] portTransformResponseData caught exception: %@", e);
    }
    
    // 隔离插件后台静默发起的非用户点击请求（精准匹配 af_silent_ 唯一前缀）：
    // 1. 绝不拦截用户手动点击的榜单（用户的 callbackId 是前端生成的，无 af_silent_ 前缀，100% 透传完整 totalDatas）；
    // 2. 插件后台发起的静默请求（如 queryFriendsBubbles、takeLook、queryTotalRank 等）若透传给前端，会导致 H5 收到 nextAction="Friend" 误判为已离开首页，从而卸载/死锁首页排行榜；
    // 对 af_silent_ 前缀的后台回包，返回纯净的空成功回包，切断对 H5 视图路由的跨页面污染。
    NSString *respId = dict[@"responseId"] ?: dict[@"callbackId"];
    if (respId.length && [respId containsString:@"af_silent_"]) {
        NSMutableDictionary *safeResp = [NSMutableDictionary dictionary];
        safeResp[@"resultStatus"] = @1000;
        safeResp[@"resultCode"] = @"SUCCESS";
        safeResp[@"success"] = @YES;
        safeResp[@"resData"] = @{@"success": @YES, @"resultCode": @"SUCCESS"};
        safeResp[@"responseId"] = respId;
        if (originalTransformResponseData) {
            return originalTransformResponseData(self, _cmd, safeResp);
        }
        return safeResp;
    }
    
    if (originalTransformResponseData) {
        return originalTransformResponseData(self, _cmd, value);
    }
    return value;
}

static void portUpdateBridgeReadyStatus(id self, SEL _cmd, id value) {
    if (originalUpdateBridgeReadyStatus) {
        originalUpdateBridgeReadyStatus(self, _cmd, value);
    }
    id controller = forestControllerForBridge(self);
    if (isEnergyRain(nil, controller)) {
        return;
    }
    static BOOL isUpdatingBridge = NO;
    if (isUpdatingBridge) return;
    isUpdatingBridge = YES;
    @try {
        if ([self respondsToSelector:@selector(isBridgeReady)] && !((BOOL (*)(id, SEL))objc_msgSend)(self, @selector(isBridgeReady))) {
            isUpdatingBridge = NO;
            return;
        }
        id controller = forestControllerForBridge(self);
        NSURL *url = [controller respondsToSelector:@selector(url)] ? [controller url] : nil;
        if (isForestHomeURL(url) && !isEarnEnergyURL(url)) {
            objc_setAssociatedObject(controller, ForestHomeBridgeKey, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            dispatch_async(dispatch_get_main_queue(), ^{
                finishForestHomeStart(controller, self);
            });
        }
    } @catch (NSException *e) {
    } @finally {
        isUpdatingBridge = NO;
    }
}

static BOOL hookMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (!cls || !selector || !replacement) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    IMP existing = method_getImplementation(method);
    if (existing == replacement) return NO; // Already hooked!
    IMP prev = method_setImplementation(method, replacement);
    if (original && !*original) {
        *original = prev;
    }
    return YES;
}

static void (*originalDTViewDidAppear)(UIViewController *self, SEL _cmd, BOOL animated);
static void portDTViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    if (originalDTViewDidAppear) originalDTViewDidAppear(self, _cmd, animated);
    NSString *clsName = NSStringFromClass(self.class);
    if ([clsName containsString:@"Launcher"] || [clsName isEqualToString:@"DTViewController"]) {
        addLogButton(self, NO);
    }
}

__attribute__((constructor))
static void installHooks(void) {
    @autoreleasepool {
        BOOL shouldInstall = NO;
        @synchronized (NSProcessInfo.class) {
            shouldInstall = class_addMethod(NSProcessInfo.class, sel_registerName("antforestPortHooksInstalled"), (IMP)portInstallMarker, "v@:");
        }
        if (!shouldInstall) return;
        initializeManager();
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *notification) {
            shouldRevealLeafOnNextForestAppearance = YES;
            [[AFStepSimulator shared] installAvailableHooks];
        }];
        [[AFStepSimulator shared] installAvailableHooks];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [[AFStepSimulator shared] installAvailableHooks]; });
        Class webController = NSClassFromString(@"H5WebViewController");
        if (webController) {
            class_addMethod(webController, @selector(antforestHandlePan:), (IMP)handleButtonPan, "v@:@");
            hookMethod(webController, @selector(viewDidLoad), (IMP)portViewDidLoad, (IMP *)&originalViewDidLoad);
            hookMethod(webController, @selector(viewDidAppear:), (IMP)portViewDidAppear, (IMP *)&originalViewDidAppear);
        }
        
        Class dtController = NSClassFromString(@"DTViewController");
        if (dtController) {
            class_addMethod(dtController, @selector(antforestHandlePan:), (IMP)handleButtonPan, "v@:@");
            hookMethod(dtController, @selector(viewDidAppear:), (IMP)portDTViewDidAppear, (IMP *)&originalDTViewDidAppear);
        }
        
        Class psdClass = NSClassFromString(@"PSDJsBridge");
        Class rvkClass = NSClassFromString(@"RVKJsBridge");
        Class targetBridgeClass = psdClass ?: rvkClass;
        if (targetBridgeClass) {
            hookMethod(targetBridgeClass, @selector(transformResponseData:), (IMP)portTransformResponseData, (IMP *)&originalTransformResponseData);
            hookMethod(targetBridgeClass, @selector(updateBridgeReadyStatus:), (IMP)portUpdateBridgeReadyStatus, (IMP *)&originalUpdateBridgeReadyStatus);
            hookMethod(targetBridgeClass, @selector(_doFlushMessageQueue:url:), (IMP)portDoFlushMessageQueue, (IMP *)&originalDoFlushMessageQueue);
#if ENABLE_PROBE_LOGS
            hookMethod(targetBridgeClass, @selector(callJsApi:url:data:callFrom:disableCheckPermission:responseCallback:), (IMP)portCallJsApiFull, (IMP *)&originalCallJsApiFull);
            hookMethod(targetBridgeClass, @selector(callJsApi:url:data:responseCallback:), (IMP)portCallJsApiShort, (IMP *)&originalCallJsApiShort);
            hookMethod(targetBridgeClass, @selector(_flushMessageQueueWithMessage:url:), (IMP)portFlushMsgWithUrl, (IMP *)&originalFlushMsgWithUrl);
            hookMethod(targetBridgeClass, @selector(_dispatchMessage:), (IMP)portDispatchMessage, (IMP *)&originalDispatchMessage);
            hookMethod(targetBridgeClass, @selector(dispatchJsapiInFastMode:responseCallback:), (IMP)portDispatchFastMode, (IMP *)&originalDispatchFastMode);
            if (rvkClass && rvkClass != targetBridgeClass) {
                hookMethod(rvkClass, @selector(callJsApi:url:data:callFrom:disableCheckPermission:responseCallback:), (IMP)portCallJsApiFull, (IMP *)&originalCallJsApiFull);
                hookMethod(rvkClass, @selector(callJsApi:url:data:responseCallback:), (IMP)portCallJsApiShort, (IMP *)&originalCallJsApiShort);
                hookMethod(rvkClass, @selector(_flushMessageQueueWithMessage:url:), (IMP)portFlushMsgWithUrl, (IMP *)&originalFlushMsgWithUrl);
                hookMethod(rvkClass, @selector(_dispatchMessage:), (IMP)portDispatchMessage, (IMP *)&originalDispatchMessage);
                hookMethod(rvkClass, @selector(dispatchJsapiInFastMode:responseCallback:), (IMP)portDispatchFastMode, (IMP *)&originalDispatchFastMode);
            }
            Class dtRpcClientClass = NSClassFromString(@"DTRpcClient");
            if (dtRpcClientClass) {
                hookMethod(dtRpcClientClass, @selector(executeOperation:), (IMP)portDTRpcExecuteOp, (IMP *)&originalDTRpcExecuteOp);
            }
#endif
        }
        
        int classCount = objc_getClassList(NULL, 0);
        if (classCount > 0) {
            Class *classes = (Class *)malloc(sizeof(Class) * classCount);
            if (classes) {
                classCount = objc_getClassList(classes, classCount);
                for (int i = 0; i < classCount; i++) {
                    hookRPCProbeMethod(classes[i]);
                }
                free(classes);
            }
        }
        NSLog(@"[AntForestPort] Bridge and controllers hooked safely.");
    }
}
