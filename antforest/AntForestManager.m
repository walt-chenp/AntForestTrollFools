//
//  AntForestManager.m
//  antforest
//
//  Created by walt-chenp.
//

#import "AntForestManager.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "Tool.h"

@implementation AntForestManager

static AntForestManager *afm = nil;
static NSDate *lastCollectStartedAt = nil;
static NSString *lastScheduledMinute = nil;
static NSMutableSet<NSString *> *recordedCollectedBubbles = nil;
static NSMutableSet<NSString *> *pendingCollectBubbles = nil;
static NSMutableSet<NSString *> *takeLookVisitedFriends = nil;
static NSString *takeLookCurrentFriendId = nil;
static BOOL takeLookRunning = NO;
static BOOL takeLookWaitingForFriend = NO;
static NSUInteger takeLookRounds = 0;
static NSUInteger takeLookRequestToken = 0;
static NSUInteger takeLookPass = 0;
static NSUInteger takeLookTotalRounds = 0;
static const NSUInteger kTakeLookMaxRounds = 150;
static const NSUInteger kTakeLookMaxPasses = 3;
static BOOL rankScanPending = NO;
static NSUInteger collectionCycle = 0;
static BOOL selfPriorityPending = NO;
static NSUInteger selfPriorityCycle = 0;
static NSMutableArray<NSString *> *deferredFriendRankIds = nil;
static NSArray<NSString *> *deferredRankedFriendIds = nil;
static NSString *lastWaterScheduledMinute = nil;
static BOOL waterRunning = NO;
static BOOL waterAwaitingHome = NO;
static BOOL waterAwaitingLimit = NO;
static BOOL waterAwaitingTransfer = NO;
static NSUInteger waterRequestToken = 0;
static NSUInteger waterRetryCount = 0;
static NSUInteger waterTransferRetryCount = 0;
static const NSTimeInterval kWaterTransferCooldown = 1.5;
static NSUInteger waterTargetCount = 0;
static NSUInteger waterSucceededCount = 0;
static NSUInteger waterQueueIndex = 0;
static NSArray<NSString *> *waterQueue = nil;
static NSString *waterCurrentUserId = nil;
static NSString *waterCurrentBizNo = nil;
static NSString *waterRunReason = nil;
static BOOL waterFriendRefreshPending = NO;
static BOOL waterLaunchAttempted = NO;
static BOOL collectAfterLaunchWater = NO;
static NSMutableArray<NSString *> *reviveQueue = nil;
static NSMutableSet<NSString *> *reviveQueuedIds = nil;
static BOOL reviveRunning = NO;
static NSString *reviveCurrentUserId = nil;
static NSUInteger reviveRequestToken = 0;
static BOOL reviveRewardRefreshNeeded = NO;
static NSMutableSet<NSString *> *todayCollectedAnimalKeys = nil;
static NSMutableDictionary<NSString *, NSNumber *> *lastAnimalCollectAttemptTimes = nil;
static NSMutableSet<NSString *> *shieldReportedFriendsInRound = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sShieldedFriendsExpireMs = nil;
static NSMutableSet<NSString *> *sDoubleCollectCheckedUsers = nil;

static NSString *getTaskActiveStartTimeString(void) {
    NSString *t = AntForestManager.sharedInstance.rewardTaskStartTime;
    if (!t.length) {
        t = [NSUserDefaults.standardUserDefaults stringForKey:@"rewardTaskStartTime"];
    }
    return t.length ? t : @"07:00";
}

// 活跃时间窗口：根据用户设置的时间（默认 07:00）动态判定。未到时间前处于静默期，仅允许能量签到，常规做任务挂起等待指定时刻；达到指定时刻后进入活跃期
// 零点（00:00~00:30）与早间高峰（07:00~07:30）为好友能量集中成熟黄金期，绝对优先收能量，禁止调度任何日常任务
static BOOL isEnergyPriorityQuietWindow(void) {
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *nowComp = [calendar components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:[NSDate date]];
    if (nowComp.hour == 0 && nowComp.minute < 30) return YES;
    if (nowComp.hour == 7 && nowComp.minute < 30) return YES;
    return NO;
}

static BOOL isWithinTaskActiveHours(void) {
    if (isEnergyPriorityQuietWindow()) {
        return NO;
    }
    NSString *startTime = getTaskActiveStartTimeString();
    NSArray *parts = [startTime componentsSeparatedByString:@":"];
    NSInteger targetHour = 7;
    NSInteger targetMinute = 0;
    if (parts.count >= 2) {
        targetHour = [parts[0] integerValue];
        targetMinute = [parts[1] integerValue];
    } else if (parts.count == 1) {
        targetHour = [parts[0] integerValue];
    }
    
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *nowComp = [calendar components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:[NSDate date]];
    NSInteger currentMinutes = nowComp.hour * 60 + nowComp.minute;
    NSInteger targetMinutes = targetHour * 60 + targetMinute;
    
    return (currentMinutes >= targetMinutes);
}

// 定义一个全局串行队列
dispatch_queue_t globalSerialQueueQuery;
dispatch_queue_t globalSerialQueueCollect;
dispatch_queue_t globalSerialQueueTest;

+(id)sharedInstance{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        afm=[[self alloc]init];
#if !ENABLE_PROBE_LOGS
        [afm clearProbeLogs];
#endif
        
        // 创建一个串行队列
        globalSerialQueueQuery = dispatch_queue_create("antforest_query", DISPATCH_QUEUE_SERIAL);
        globalSerialQueueCollect = dispatch_queue_create("antforest_collect", DISPATCH_QUEUE_SERIAL);
        globalSerialQueueTest = dispatch_queue_create("antforest_test", DISPATCH_QUEUE_SERIAL);
        recordedCollectedBubbles = [NSMutableSet set];
        pendingCollectBubbles = [NSMutableSet set];
        takeLookVisitedFriends = [NSMutableSet set];
        deferredFriendRankIds = [NSMutableArray array];
        reviveQueue = [NSMutableArray array];
        reviveQueuedIds = [NSMutableSet set];
        todayCollectedAnimalKeys = [NSMutableSet set];
        lastAnimalCollectAttemptTimes = [NSMutableDictionary dictionary];
        shieldReportedFriendsInRound = [NSMutableSet set];
        sDoubleCollectCheckedUsers = [NSMutableSet set];
        afm.rewardTaskStartTime = [[NSUserDefaults standardUserDefaults] stringForKey:@"rewardTaskStartTime"] ?: @"07:00";
        [afm ensureBackgroundPulseTimer];
        
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationSignificantTimeChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification * _Nonnull note) {
            [afm checkAndResetTodayEnergyIfNeeded];
        }];
        
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification * _Nonnull note) {
            [afm checkAndResetTodayEnergyIfNeeded];
            if (isEnergyPriorityQuietWindow()) {
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [afm notifyActiveH5PageToRefresh];
                if (afm.enableAutoFarmTasks && afm.farmBridge) {
                    [afm queryFarmTaskListWithForce:YES];
                    [afm claimAllVisibleFarmRewardsOnWebView];
                }
            });
        }];
    });
    return afm;
}

- (NSInteger)waterGrams {
    switch (self.waterEnergyId) {
        case 40: return 18;
        case 41: return 33;
        case 42: return 66;
        default: return 10;
    }
}

+ (NSString *)extractNameFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    NSString *maskedFallback = nil;
    for (NSString *key in @[ @"remarkName", @"displayName", @"nickName", @"userName", @"name", @"userDisplayName", @"showName", @"realName", @"alias" ]) {
        id val = dict[key];
        if ([val isKindOfClass:NSString.class]) {
            NSString *str = [(NSString *)val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (str.length > 0 && ![str isEqualToString:@"好友"]) {
                if (![str containsString:@"*"]) return str;
                if (!maskedFallback) maskedFallback = str;
            }
        }
    }
    for (NSString *subKey in @[ @"userBaseInfo", @"userInfo", @"contact", @"extInfo" ]) {
        id subDict = dict[subKey];
        if ([subDict isKindOfClass:NSDictionary.class]) {
            NSString *nested = [self extractNameFromDictionary:subDict];
            if (nested.length > 0) {
                if (![nested containsString:@"*"]) return nested;
                if (!maskedFallback) maskedFallback = nested;
            }
        }
    }
    return maskedFallback;
}

+ (nullable NSString *)extractAvatarURLFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[ @"headImg", @"avatar", @"headPortrait", @"avatarUrl", @"headImageUrl", @"mediumIcon", @"largeIcon", @"icon", @"tinyIcon", @"photo", @"portrait" ]) {
        id val = dict[key];
        if ([val isKindOfClass:NSString.class]) {
            NSString *str = [(NSString *)val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([str hasPrefix:@"http://"] || [str hasPrefix:@"https://"]) {
                return str;
            }
        }
    }
    for (NSString *subKey in @[ @"userBaseInfo", @"userInfo", @"contact", @"extInfo" ]) {
        id subDict = dict[subKey];
        if ([subDict isKindOfClass:NSDictionary.class]) {
            NSString *nested = [self extractAvatarURLFromDictionary:subDict];
            if (nested.length > 0) return nested;
        }
    }
    return nil;
}

+ (NSString *)extractUserIdFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[ @"userId", @"userID", @"uid", @"id" ]) {
        id val = dict[key];
        if ([val isKindOfClass:NSString.class] && [(NSString *)val length] > 0) return (NSString *)val;
        if ([val isKindOfClass:NSNumber.class]) return [(NSNumber *)val stringValue];
    }
    for (NSString *subKey in @[ @"userBaseInfo", @"userInfo", @"contact" ]) {
        id subDict = dict[subKey];
        if ([subDict isKindOfClass:NSDictionary.class]) {
            NSString *nested = [self extractUserIdFromDictionary:subDict];
            if (nested.length > 0) return nested;
        }
    }
    return nil;
}

- (void)mergeContactInfo:(NSDictionary *)info forUserId:(NSString *)uid {
    if (!uid.length || ![info isKindOfClass:NSDictionary.class]) return;
    @synchronized(self) {
        NSMutableDictionary *existing = [self.friendsName[uid] isKindOfClass:NSDictionary.class] ? [self.friendsName[uid] mutableCopy] : [NSMutableDictionary dictionary];
        NSString *oldName = [AntForestManager extractNameFromDictionary:existing];
        NSString *newName = [AntForestManager extractNameFromDictionary:info];
        BOOL oldIsClean = (oldName.length > 0 && ![oldName isEqualToString:@"好友"] && ![oldName containsString:@"*"]);
        BOOL newIsClean = (newName.length > 0 && ![newName isEqualToString:@"好友"] && ![newName containsString:@"*"]);
        
        // 仅合并有效字段，严禁用残缺/脱敏字段覆盖已有的完整昵称与头像
        for (NSString *key in info) {
            id val = info[key];
            if (!val || val == (id)[NSNull null]) continue;
            if ([val isKindOfClass:NSString.class] && [(NSString *)val length] == 0) continue;
            if (oldIsClean && ([key isEqualToString:@"displayName"] || [key isEqualToString:@"nickName"] || [key isEqualToString:@"userName"] || [key isEqualToString:@"name"] || [key isEqualToString:@"remarkName"])) {
                if ([val isKindOfClass:NSString.class] && ([(NSString *)val containsString:@"*"] || [(NSString *)val isEqualToString:@"好友"])) {
                    continue;
                }
            }
            existing[key] = val;
        }
        if (newIsClean) {
            existing[@"displayName"] = newName;
        } else if (oldIsClean) {
            existing[@"displayName"] = oldName;
        } else if (newName.length && !existing[@"displayName"]) {
            existing[@"displayName"] = newName;
        }
        NSString *newAvatar = [AntForestManager extractAvatarURLFromDictionary:info];
        if (newAvatar.length) {
            existing[@"avatar"] = newAvatar;
        }
        self.friendsName[uid] = existing;
    }
}

- (NSString *)waterDisplayNameForUser:(NSString *)uid {
    return [self friendDisplayNameForUser:uid];
}

- (NSString *)friendDisplayNameForUser:(NSString *)uid {
    if (!uid.length) return @"好友";
    if ([uid isEqualToString:self.myUserId]) return @"自己";
    NSDictionary *contact = nil;
    @synchronized(self) {
        contact = [self.friendsName[uid] isKindOfClass:NSDictionary.class] ? self.friendsName[uid] : nil;
    }
    NSString *name = [AntForestManager extractNameFromDictionary:contact];
    return name.length ? name : @"好友";
}

- (nullable NSString *)avatarURLForUser:(NSString *)uid {
    if (!uid.length) return nil;
    NSDictionary *contact = nil;
    @synchronized(self) {
        contact = [self.friendsName[uid] isKindOfClass:NSDictionary.class] ? self.friendsName[uid] : nil;
    }
    return [AntForestManager extractAvatarURLFromDictionary:contact];
}

- (void)ensureFriendProfilesLoaded {
    if (!self.jsBridge) return;
    static NSTimeInterval sLastProfileQueryTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastProfileQueryTime < 8.0) return;
    NSMutableOrderedSet<NSString *> *allUids = [NSMutableOrderedSet orderedSet];
    @synchronized(self) {
        for (NSString *uid in self.friendsRank.allKeys) { if (uid.length) [allUids addObject:uid]; }
        for (NSString *uid in self.waterFriendIds) { if (uid.length) [allUids addObject:uid]; }
        for (NSString *uid in self.energyRainGrantFriends) { if (uid.length) [allUids addObject:uid]; }
        for (NSString *uid in self.manorHireFriendIds) { if (uid.length) [allUids addObject:uid]; }
        for (NSString *uid in self.friendsName.allKeys) { if (uid.length) [allUids addObject:uid]; }
    }
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *uid in allUids) {
        if ([uid isEqualToString:self.myUserId]) continue;
        NSString *name = [self friendDisplayNameForUser:uid];
        NSString *avatar = [self avatarURLForUser:uid];
        BOOL needName = (!name.length || [name isEqualToString:@"好友"] || [name isEqualToString:uid] || [name containsString:@"*"]);
        BOOL needAvatar = (!avatar.length);
        if (needName || needAvatar) {
            [missing addObject:uid];
        }
    }
    if (!missing.count) return;
    sLastProfileQueryTime = now;
    NSUInteger batchSize = 50;
    NSUInteger batchIdx = 0;
    for (NSUInteger i = 0; i < missing.count; i += batchSize) {
        NSRange range = NSMakeRange(i, MIN(batchSize, missing.count - i));
        NSArray<NSString *> *chunk = [missing subarrayWithRange:range];
        NSMutableArray<NSString *> *quoted = [NSMutableArray arrayWithCapacity:chunk.count];
        for (NSString *u in chunk) {
            [quoted addObject:[NSString stringWithFormat:@"\"%@\"", u]];
        }
        NSString *uidsArg = [quoted componentsJoinedByString:@","];
        double delay = batchIdx * 0.35;
        batchIdx++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self queryAccount:uidsArg];
        });
    }
}

static NSString *waterTodayKey(void) {
    return getCurrentDateString();
}

static NSMutableDictionary<NSString *, NSNumber *> *waterDailyCounts(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *today = waterTodayKey();
    if (![[defaults stringForKey:@"waterDailyDate"] isEqualToString:today]) {
        [defaults setObject:today forKey:@"waterDailyDate"];
        [defaults setObject:@{} forKey:@"waterDailyCounts"];
    }
    NSDictionary *saved = [defaults dictionaryForKey:@"waterDailyCounts"] ?: @{};
    return [saved mutableCopy];
}

static void saveWaterDailyCounts(NSDictionary *counts) {
    [NSUserDefaults.standardUserDefaults setObject:counts forKey:@"waterDailyCounts"];
}

static NSString *waterJSONString(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static id waterFindValue(id value, NSString *key, NSUInteger depth) {
    if (depth > 8) return nil;
    if ([value isKindOfClass:NSDictionary.class]) {
        id direct = value[key];
        if (direct) return direct;
        for (id child in [(NSDictionary *)value allValues]) {
            id found = waterFindValue(child, key, depth + 1);
            if (found) return found;
        }
    } else if ([value isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)value) {
            id found = waterFindValue(child, key, depth + 1);
            if (found) return found;
        }
    }
    return nil;
}

static BOOL waterResponseSucceeded(id value) {
    id success = waterFindValue(value, @"success", 0);
    if ([success respondsToSelector:@selector(boolValue)] && [success boolValue]) return YES;
    id result = waterFindValue(value, @"resultCode", 0);
    if ([result isKindOfClass:NSString.class] && [result caseInsensitiveCompare:@"SUCCESS"] == NSOrderedSame) return YES;
    result = waterFindValue(value, @"result", 0);
    return [result respondsToSelector:@selector(integerValue)] && [result integerValue] == 1;
}

static NSString *waterResponseCode(id value) {
    id code = waterFindValue(value, @"resultCode", 0);
    return [code isKindOfClass:NSString.class] ? [(NSString *)code uppercaseString] : @"";
}

static BOOL waterResponseInsufficient(id value) {
    for (NSString *key in @[ @"resultCode", @"resultDesc", @"resultMessage", @"errorCode", @"errorMsg", @"message", @"memo", @"desc" ]) {
        id candidate = waterFindValue(value, key, 0);
        if (![candidate isKindOfClass:NSString.class]) continue;
        NSString *text = [(NSString *)candidate lowercaseString];
        if ([text containsString:@"insufficient"] || [text containsString:@"not enough"] || [text containsString:@"能量不足"] || [text containsString:@"能量不够"]) return YES;
    }
    return NO;
}

static NSString *waterResponseSummary(id value) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in @[ @"success", @"result", @"resultCode", @"resultDesc", @"resultMessage", @"errorCode", @"errorMsg", @"message", @"memo", @"desc", @"waterLimit" ]) {
        id candidate = waterFindValue(value, key, 0);
        if (!candidate || candidate == NSNull.null) continue;
        NSString *text = [candidate isKindOfClass:NSString.class] ? candidate : [candidate description];
        if (text.length > 80) text = [[text substringToIndex:80] stringByAppendingString:@"…"];
        [parts addObject:[NSString stringWithFormat:@"%@=%@", key, text]];
    }
    return parts.count ? [parts componentsJoinedByString:@"，"] : @"未发现状态字段";
}

static BOOL isWithinReviveHours(void) {
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *comp = [calendar components:NSCalendarUnitHour fromDate:[NSDate date]];
    return (comp.hour >= 6 && comp.hour <= 23);
}

static BOOL canReviveFriendBubble(NSDictionary *dictRank) {
    if (![dictRank isKindOfClass:NSDictionary.class]) return NO;
    
    NSDictionary *resData = [dictRank[@"resData"] isKindOfClass:NSDictionary.class] ? dictRank[@"resData"] : nil;
    
    // 1. 检查 wateringBubbles 列表中的 fuhuo/protect/reborn 气泡（好友首页特征）
    NSArray *wBubbles = dictRank[@"wateringBubbles"] ?: resData[@"wateringBubbles"];
    if ([wBubbles isKindOfClass:NSArray.class]) {
        for (id b in wBubbles) {
            if ([b isKindOfClass:NSDictionary.class]) {
                NSDictionary *ext = [b[@"extInfo"] isKindOfClass:NSDictionary.class] ? b[@"extInfo"] : nil;
                // 若该气泡有明确不可复活原因（如已被他人复活或超期），跳过该气泡，继续遍历其他气泡
                if (ext && ext[@"notProtectReason"]) {
                    continue;
                }
                if (b[@"canProtect"] != nil && ![b[@"canProtect"] boolValue]) {
                    continue;
                }
                NSString *bizType = [NSString stringWithFormat:@"%@", b[@"bizType"] ?: @""];
                NSString *subBiz = [NSString stringWithFormat:@"%@", b[@"subBizType"] ?: @""];
                if ([b[@"canProtect"] boolValue] || [b[@"canRevive"] boolValue] || [b[@"canReborn"] boolValue] ||
                    [ext[@"canProtect"] boolValue] || [ext[@"canRevive"] boolValue] || [ext[@"canReborn"] boolValue] ||
                    [bizType isEqualToString:@"fuhuo"] || [bizType containsString:@"protect"] || [bizType containsString:@"reborn"] ||
                    [subBiz isEqualToString:@"fuhuo"] || [subBiz containsString:@"protect"] || [subBiz containsString:@"reborn"]) {
                    return YES;
                }
            }
        }
    }
    
    // 2. 检查 bubbles 列表（部分页面返回的通用气泡列表）
    NSArray *bubbles = dictRank[@"bubbles"] ?: resData[@"bubbles"];
    if ([bubbles isKindOfClass:NSArray.class]) {
        for (id b in bubbles) {
            if ([b isKindOfClass:NSDictionary.class]) {
                NSDictionary *ext = [b[@"extInfo"] isKindOfClass:NSDictionary.class] ? b[@"extInfo"] : nil;
                if (ext && ext[@"notProtectReason"]) continue;
                NSString *bizType = [NSString stringWithFormat:@"%@", b[@"bizType"] ?: @""];
                NSString *subBiz = [NSString stringWithFormat:@"%@", b[@"subBizType"] ?: @""];
                if ([b[@"canProtect"] boolValue] || [b[@"canRevive"] boolValue] || [b[@"canReborn"] boolValue] ||
                    [bizType isEqualToString:@"fuhuo"] || [bizType containsString:@"protect"] || [bizType containsString:@"reborn"] ||
                    [subBiz isEqualToString:@"fuhuo"] || [subBiz containsString:@"protect"] || [subBiz containsString:@"reborn"]) {
                    return YES;
                }
            }
        }
    }
    
    // 3. 检查 userEnergy / userForest 结构
    NSDictionary *ue = [dictRank[@"userEnergy"] isKindOfClass:NSDictionary.class] ? dictRank[@"userEnergy"] : ([resData[@"userEnergy"] isKindOfClass:NSDictionary.class] ? resData[@"userEnergy"] : nil);
    if (ue) {
        if ([ue[@"canProtectBubble"] boolValue] || [ue[@"canReviveBubble"] boolValue] || [ue[@"canProtect"] boolValue] ||
            [ue[@"canRebornBubble"] boolValue] || [ue[@"canReborn"] boolValue] || [ue[@"hasProtectBubble"] boolValue] || [ue[@"hasRebornBubble"] boolValue]) {
            return YES;
        }
    }
    
    // 4. 检查全量常规字段与标识（涵盖 protect/reborn/revive/fuhuo 各种命名变体）
    static NSArray<NSString *> *reviveKeys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reviveKeys = @[
            @"canProtectBubble", @"canProtect", @"protectBubble", @"canProtectEnergy",
            @"canRevive", @"canReviveBubble", @"energyRevive", @"reviveBubble",
            @"hasProtectBubble", @"hasReviveBubble", @"hasRebornBubble",
            @"canHelpRevive", @"canHelpProtect", @"canHelpReborn",
            @"canReborn", @"canRebornBubble", @"rebornBubble",
            @"protectFlag", @"rebornFlag", @"reviveFlag", @"fuhuoFlag",
            @"canProtectReborn", @"hasProtectReborn"
        ];
    });
    for (NSString *key in reviveKeys) {
        id val = dictRank[key] ?: (resData ? resData[key] : nil);
        if (val && val != NSNull.null) {
            if ([val respondsToSelector:@selector(boolValue)] && [val boolValue]) return YES;
            if ([val isKindOfClass:NSString.class]) {
                NSString *str = (NSString *)val;
                if ([str isEqualToString:@"Y"] || [str isEqualToString:@"1"] || [str caseInsensitiveCompare:@"true"] == NSOrderedSame) return YES;
            }
        }
    }
    
    // 5. 检查状态枚举值（protectStatus / rebornStatus / reviveStatus）
    for (NSString *key in @[ @"protectStatus", @"rebornStatus", @"reviveStatus" ]) {
        id pStatus = dictRank[key] ?: (resData ? resData[key] : nil);
        if (pStatus && pStatus != NSNull.null) {
            if ([pStatus respondsToSelector:@selector(integerValue)] && [pStatus integerValue] == 1) return YES;
            if ([pStatus isKindOfClass:NSString.class]) {
                NSString *str = (NSString *)pStatus;
                if ([str containsString:@"PROTECT"] || [str containsString:@"REVIVE"] || [str containsString:@"REBORN"] || [str containsString:@"CAN"]) return YES;
            }
        }
    }
    
    // 6. 检查待复活奖励能量字段（如 protectRewardEnergy: 5, rebornEnergy: "5g" 等）
    for (NSString *key in @[ @"protectRewardEnergy", @"rebornRewardEnergy", @"protectEnergy", @"rebornEnergy", @"reviveEnergy" ]) {
        id val = dictRank[key] ?: (resData ? resData[key] : nil);
        if (val && val != NSNull.null) {
            if ([val respondsToSelector:@selector(integerValue)] && [val integerValue] > 0) return YES;
            if ([val isKindOfClass:NSString.class]) {
                NSString *str = (NSString *)val;
                if ([str containsString:@"5"]) return YES;
            }
        }
    }
    
    // 7. 检查 UI 气泡徽章与标签（即用户排行榜截图右侧醒目的橙色“+5g”待复活气泡）
    for (NSString *key in @[ @"actionText", @"rightDesc", @"tag", @"tagText", @"tagDesc", @"badge", @"badgeText", @"bubbleText", @"subTitle", @"operateType", @"buttonText", @"robFlag", @"userRobFlag" ]) {
        id val = dictRank[key] ?: (resData ? resData[key] : nil);
        if (val && val != NSNull.null) {
            if ([val isKindOfClass:NSString.class]) {
                NSString *text = (NSString *)val;
                if ([text containsString:@"+5g"] || [text containsString:@"+5G"] || [text containsString:@"5g"] ||
                    [text containsString:@"复活"] || [text containsString:@"reborn"] || [text containsString:@"protect"]) {
                    return YES;
                }
            } else if ([val isKindOfClass:NSDictionary.class]) {
                NSDictionary *d = (NSDictionary *)val;
                for (id subVal in d.allValues) {
                    if ([subVal isKindOfClass:NSString.class]) {
                        NSString *text = (NSString *)subVal;
                        if ([text containsString:@"+5g"] || [text containsString:@"+5G"] || [text containsString:@"5g"] ||
                            [text containsString:@"复活"] || [text containsString:@"reborn"] || [text containsString:@"protect"]) {
                            return YES;
                        }
                    }
                }
            }
        }
    }
    
    // 8. 检查 robFlags 列表（部分接口将标记放在数组内）
    for (NSString *key in @[ @"robFlags", @"userRobFlags", @"userRobFlagList", @"tags" ]) {
        id list = dictRank[key] ?: (resData ? resData[key] : nil);
        if ([list isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)list) {
                NSString *text = [NSString stringWithFormat:@"%@", item];
                if ([text containsString:@"protect"] || [text containsString:@"reborn"] ||
                    [text containsString:@"revive"] || [text containsString:@"fuhuo"] ||
                    [text containsString:@"5g"] || [text containsString:@"5G"]) {
                    return YES;
                }
            }
        }
    }
    
    // 9. 智能兜底扫描：遍历排行榜条目中的非常规字段，精准识别任何含有 +5g 或 protect/reborn 特征的属性
    static NSSet<NSString *> *excludedNameKeys = nil;
    static dispatch_once_t onceExclude;
    dispatch_once(&onceExclude, ^{
        excludedNameKeys = [NSSet setWithObjects:@"userId", @"userName", @"displayName", @"loginId", @"realName",
                            @"avatar", @"icon", @"headImg", @"photo", @"mediumIcon", @"tinyIcon", @"largeIcon",
                            @"rank", @"ranking", @"energy", @"certificateCount", @"canCollectEnergy", nil];
    });
    for (NSString *key in dictRank) {
        if ([excludedNameKeys containsObject:key]) continue;
        id val = dictRank[key];
        if ([val isKindOfClass:NSString.class]) {
            NSString *str = (NSString *)val;
            if ([str containsString:@"+5g"] || [str containsString:@"+5G"]) {
                return YES;
            }
            NSString *lowKey = key.lowercaseString;
            if (([lowKey containsString:@"reborn"] || [lowKey containsString:@"fuhuo"] || ([lowKey containsString:@"protect"] && ![lowKey containsString:@"shield"])) &&
                ([str isEqualToString:@"Y"] || [str isEqualToString:@"1"] || [str caseInsensitiveCompare:@"true"] == NSOrderedSame || [str containsString:@"CAN"])) {
                return YES;
            }
        } else if ([val isKindOfClass:NSNumber.class]) {
            NSString *lowKey = key.lowercaseString;
            if (([lowKey containsString:@"reborn"] || [lowKey containsString:@"fuhuo"] || ([lowKey containsString:@"protect"] && ![lowKey containsString:@"shield"])) &&
                [val boolValue]) {
                return YES;
            }
        }
    }
    
    return NO;
}

static NSInteger reviveDailyCount(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *today = getCurrentDateString();
    if (![[defaults stringForKey:@"autoReviveDate"] isEqualToString:today]) {
        [defaults setObject:today forKey:@"autoReviveDate"];
        [defaults setObject:@[] forKey:@"autoReviveSuccessFriendsToday"];
        [defaults setBool:NO forKey:@"autoReviveLimitReachedToday"];
        [defaults setInteger:0 forKey:@"autoReviveCount"];
        [defaults synchronize];
        [reviveQueue removeAllObjects];
        [reviveQueuedIds removeAllObjects];
    }
    if ([defaults boolForKey:@"autoReviveLimitReachedToday"]) {
        return 6;
    }
    NSArray *successList = [defaults arrayForKey:@"autoReviveSuccessFriendsToday"];
    if ([successList isKindOfClass:NSArray.class]) {
        return successList.count;
    }
    // 首次运行或兼容旧版本：清空旧版本残留的脏数据 autoReviveCount，重置为 0
    [defaults setObject:@[] forKey:@"autoReviveSuccessFriendsToday"];
    [defaults setBool:NO forKey:@"autoReviveLimitReachedToday"];
    [defaults setInteger:0 forKey:@"autoReviveCount"];
    [defaults synchronize];
    return 0;
}

- (void)reviveRefreshRewardIfNeeded {
    if (!reviveRewardRefreshNeeded || !self.enableSelfCollect || !self.jsBridge) return;
    reviveRewardRefreshNeeded = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.enableSelfCollect && self.jsBridge) {
            [self recordStage:@"复活奖励：请求本人首页"];
            [self queryMyBubbles];
        }
    });
}

- (void)reviveStopWithReason:(NSString *)reason {
    reviveRunning = NO;
    reviveCurrentUserId = nil;
    reviveRequestToken++;
    [reviveQueue removeAllObjects];
    if (reason.length) [self recordStage:[NSString stringWithFormat:@"复活 · %@", reason]];
    [self reviveRefreshRewardIfNeeded];
}

- (void)reviveSendNext {
    if (!isWithinReviveHours()) {
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        return;
    }
    if (!self.enableAutoRevive) {
        if (reviveRunning) [self reviveStopWithReason:@"任务已停止"];
        return;
    }
    if (!self.jsBridge) {
        [self probeAndRestoreBridges];
        if (!self.jsBridge) {
            reviveRunning = NO;
            reviveCurrentUserId = nil;
            return;
        }
    }
    if (reviveDailyCount() >= 6) {
        [NSUserDefaults.standardUserDefaults setInteger:6 forKey:@"autoReviveCount"];
        [self recordStage:@"复活 · 帮复活能量已达支付宝官方上限（6/6 次）"];
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        [reviveQueue removeAllObjects];
        return;
    }
    if (!reviveQueue.count) {
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        [self reviveRefreshRewardIfNeeded];
        return;
    }
    reviveRunning = YES;
    reviveCurrentUserId = reviveQueue.firstObject;
    [reviveQueue removeObjectAtIndex:0];
    NSUInteger token = ++reviveRequestToken;
    NSString *timestamp = [NSString stringWithFormat:@"%ld", (long)(NSDate.date.timeIntervalSince1970 * 1000)];
    NSString *name = [self friendDisplayNameForUser:reviveCurrentUserId];
    // 对齐 Sesame-GR AntForestRpcCall.protectBubble：source 使用 ANT_FOREST_H5
    NSDictionary *body = @{ @"targetUserId": reviveCurrentUserId, @"version": @"20241025", @"source": @"ANT_FOREST_H5" };
    NSDictionary *data = @{ @"handlerName": @"rpc", @"data": @{ @"operationType": @"alipay.antforest.forest.h5.protectBubble", @"headers": @{ @"source": @"chInfo_ch_appcenter__chsub_9patch", @"ags-source": @"chInfo_ch_appcenter__chsub_9patch" }, @"requestData": @[body], @"getResponse": @YES }, @"callbackId": [NSString stringWithFormat:@"revive_%@.%@", timestamp, [AntForestManager getNumberRandom:12]] };
    NSString *queue1 = waterJSONString(@[data]);
    if (!queue1.length) {
        if (reviveCurrentUserId.length) [reviveQueuedIds addObject:reviveCurrentUserId];
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        if (reviveQueue.count > 0) [self reviveSendNext];
        return;
    }
    NSString *url = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    [self recordStage:[NSString stringWithFormat:@"复活 · 请求帮助好友“%@”复活能量", name]];
    [self safeFlushBridge:self.jsBridge message:queue1 url:url];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (reviveRunning && token == reviveRequestToken) {
            NSString *timeoutUser = reviveCurrentUserId;
            static NSMutableDictionary<NSString *, NSNumber *> *sReviveTimeoutCounts = nil;
            if (!sReviveTimeoutCounts) sReviveTimeoutCounts = [NSMutableDictionary dictionary];
            NSInteger tCount = timeoutUser.length ? ([sReviveTimeoutCounts[timeoutUser] integerValue] + 1) : 2;
            if (timeoutUser.length) {
                sReviveTimeoutCounts[timeoutUser] = @(tCount);
                if (tCount >= 2) [reviveQueuedIds addObject:timeoutUser];
            }
            [self recordStage:[NSString stringWithFormat:@"复活 · 帮助好友“%@”复活回包超时，尝试下一位", name]];
            reviveRunning = NO;
            reviveCurrentUserId = nil;
            reviveRequestToken++;
            if (self.enableAutoRevive && reviveQueue.count > 0) {
                [self reviveSendNext];
            } else {
                [self reviveRefreshRewardIfNeeded];
            }
        }
    });
}

static NSTimeInterval sReviveRobFlagScanActiveAt = 0;

// 对齐 Sesame-GR：通过 fillUserRobFlag 批量探测全量好友的 canProtectBubble（现代支付宝总榜经常不返回 canProtectBubble，必须用 fillUserRobFlag 补全）
- (void)scanFriendsForReviveViaRobFlag {
    if (!self.enableAutoRevive || !isWithinReviveHours() || !self.jsBridge) return;
    if (reviveDailyCount() >= 6) return;
    static NSTimeInterval sLastReviveRobFlagScanTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastReviveRobFlagScanTime < 600.0) return;
    NSArray<NSString *> *allUids = nil;
    @synchronized(self) {
        allUids = [self.friendsRank.allKeys copy];
    }
    if (!allUids.count) return;
    sLastReviveRobFlagScanTime = now;
    
    NSMutableArray<NSString *> *targetUids = [NSMutableArray array];
    for (NSString *uid in allUids) {
        if (!uid.length || [uid isEqualToString:self.myUserId]) continue;
        if ([reviveQueuedIds containsObject:uid]) continue;
        [targetUids addObject:uid];
        if (targetUids.count >= 200) break;
    }
    if (!targetUids.count) return;
    sReviveRobFlagScanActiveAt = now;
    
    NSUInteger batchSize = 20;
    NSUInteger batchIdx = 0;
    for (NSUInteger i = 0; i < targetUids.count; i += batchSize) {
        NSRange range = NSMakeRange(i, MIN(batchSize, targetUids.count - i));
        NSArray<NSString *> *chunk = [targetUids subarrayWithRange:range];
        NSMutableArray<NSString *> *quoted = [NSMutableArray arrayWithCapacity:chunk.count];
        for (NSString *u in chunk) {
            [quoted addObject:[NSString stringWithFormat:@"\"%@\"", u]];
        }
        NSString *uidsJson = [quoted componentsJoinedByString:@","];
        double delay = 1.0 + batchIdx * 0.65;
        batchIdx++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!self.enableAutoRevive || !isWithinReviveHours() || reviveDailyCount() >= 6 || !self.jsBridge) return;
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *cbId = [NSString stringWithFormat:@"rpc_af_silent_revive_robflag_%@.%@", ts, [AntForestManager getNumberRandom:12]];
            NSString *arg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.fillUserRobFlag\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"userIdList\":[%@],\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"%@\"}]", uidsJson, cbId];
            [self safeFlushBridge:self.jsBridge message:arg url:@"https://render.alipay.com/p/yuyan/180020010001247580/home.html"];
        });
    }
}

- (void)queueAutoReviveForUser:(NSString *)userId {
    if (!isWithinReviveHours()) return;
    if (!self.enableAutoRevive || !userId.length || [userId isEqualToString:self.myUserId]) return;
    NSInteger count = reviveDailyCount();
    if (count >= 6) {
        static NSDate *lastLimitLoggedDate = nil;
        if (!lastLimitLoggedDate || [[NSDate date] timeIntervalSinceDate:lastLimitLoggedDate] > 180) {
            lastLimitLoggedDate = [NSDate date];
            [self recordStage:[NSString stringWithFormat:@"复活 · 帮复活能量今日已达 6/6 上限，跳过后续好友（今日已成功复活 %ld 位）", (long)count]];
        }
        return;
    }
    if (reviveRunning && [reviveCurrentUserId isEqualToString:userId]) return;
    if ([reviveQueue containsObject:userId]) return;
    if ([reviveQueuedIds containsObject:userId]) return;
    NSString *name = [AntForestManager extractNameFromDictionary:self.friendsName[userId]] ?: @"好友";
    [self recordStage:[NSString stringWithFormat:@"复活 · 发现好友“%@”有待复活能量(+5g)，加入复活队列", name]];
    [reviveQueue addObject:userId];
    if (!reviveRunning) [self reviveSendNext];
}

- (void)handleAutoReviveResponse:(id)args {
    if (!reviveRunning || ![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *dict = (NSDictionary *)args;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : dict;
    if (!resData) return;
    NSString *name = [self friendDisplayNameForUser:reviveCurrentUserId];
    BOOL isSuccess = waterResponseSucceeded(resData) || waterResponseSucceeded(dict) ||
                     [resData[@"success"] boolValue] || [dict[@"success"] boolValue] ||
                     [[resData[@"resultCode"] description] isEqualToString:@"SUCCESS"] ||
                     [[dict[@"resultCode"] description] isEqualToString:@"SUCCESS"];
    if (isSuccess) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSMutableArray *successList = [[defaults arrayForKey:@"autoReviveSuccessFriendsToday"] ?: @[] mutableCopy];
        if (reviveCurrentUserId.length && ![successList containsObject:reviveCurrentUserId]) {
            [successList addObject:reviveCurrentUserId];
            [defaults setObject:successList forKey:@"autoReviveSuccessFriendsToday"];
            [defaults setInteger:successList.count forKey:@"autoReviveCount"];
        }
        if (reviveCurrentUserId.length) [reviveQueuedIds addObject:reviveCurrentUserId];
        NSInteger count = successList.count;
        NSInteger vitalityGain = [resData[@"vitalityAmount"] integerValue];
        if (vitalityGain > 0) {
            [self recordStage:[NSString stringWithFormat:@"复活 · 成功帮助好友“%@”复活能量（活力值+%ld，今日 %ld/6 次）", name, (long)vitalityGain, (long)MIN((NSInteger)6, count)]];
        } else {
            [self recordStage:[NSString stringWithFormat:@"复活 · 成功帮助好友“%@”复活能量（今日 %ld/6 次）", name, (long)MIN((NSInteger)6, count)]];
        }
        reviveRewardRefreshNeeded = YES;
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        reviveRequestToken++;
        double delaySec = 1.2 + (arc4random_uniform(1000) / 1000.0);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.enableAutoRevive) [self reviveSendNext];
        });
    } else {
        NSString *code = waterResponseCode(resData);
        if ([code isEqualToString:@"TARGET_USER_PROTECT_BY_ENERGY_SHIELD"]) {
            if (reviveCurrentUserId.length) [reviveQueuedIds addObject:reviveCurrentUserId];
            [self recordStage:[NSString stringWithFormat:@"复活 · 好友“%@”已有能量保护罩，已跳过", name]];
            reviveRunning = NO;
            reviveCurrentUserId = nil;
            reviveRequestToken++;
            double delaySec = 1.0 + (arc4random_uniform(800) / 1000.0);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (self.enableAutoRevive) [self reviveSendNext];
            });
            return;
        }
        
        NSString *memo = [NSString stringWithFormat:@"%@ %@", resData[@"resultDesc"] ?: @"", resData[@"memo"] ?: dict[@"memo"] ?: @""];
        BOOL isDailyLimit = [code isEqualToString:@"PROTECT_REBORN_TIRED"] ||
                            [code isEqualToString:@"DAILY_PROTECT_LIMIT"] ||
                            [code isEqualToString:@"TODAY_PROTECT_LIMIT"] ||
                            [code isEqualToString:@"USER_DAILY_PROTECT_LIMIT"] ||
                            [code isEqualToString:@"DAILY_LIMIT_EXCEEDED"] ||
                            [memo containsString:@"今天帮助复活次数已达上限"] ||
                            [memo containsString:@"今日帮助复活次数已达上限"] ||
                            [memo containsString:@"今日复活次数已达上限"] ||
                            [memo containsString:@"今天复活次数已达上限"] ||
                            [memo containsString:@"每日最多帮助"];
        if (isDailyLimit) {
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"autoReviveLimitReachedToday"];
            [NSUserDefaults.standardUserDefaults setInteger:6 forKey:@"autoReviveCount"];
            [NSUserDefaults.standardUserDefaults synchronize];
            [self recordStage:@"复活 · 帮复活能量已达支付宝官方上限（今天已用完，明天再继续吧）"];
            reviveRunning = NO;
            reviveCurrentUserId = nil;
            reviveRequestToken++;
            [reviveQueue removeAllObjects];
            return;
        }
        
        if (reviveCurrentUserId.length) [reviveQueuedIds addObject:reviveCurrentUserId];
        [self recordStage:[NSString stringWithFormat:@"复活 · 帮助好友“%@”复活未完成：%@，尝试下一位", name, waterResponseSummary(resData)]];
        reviveRunning = NO;
        reviveCurrentUserId = nil;
        reviveRequestToken++;
        double delaySec = 1.0 + (arc4random_uniform(800) / 1000.0);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.enableAutoRevive) [self reviveSendNext];
        });
    }
}

- (void)waterFinishCurrentFriendWithStatus:(NSString *)status {
    NSString *name = [self waterDisplayNameForUser:waterCurrentUserId];
    if (status.length) [self recordStage:[NSString stringWithFormat:@"浇水 · %@：%@", name, status]];
    waterQueueIndex++;
    waterCurrentUserId = nil;
    waterCurrentBizNo = nil;
    waterTargetCount = 0;
    waterSucceededCount = 0;
    waterRetryCount = 0;
    waterAwaitingHome = waterAwaitingLimit = waterAwaitingTransfer = NO;
    waterRequestToken++;
    [self performSelector:@selector(waterStartNextFriend) withObject:nil afterDelay:kWaterTransferCooldown];
}

- (void)waterStopWithReason:(NSString *)reason {
    if (!waterRunning) return;
    waterRunning = NO;
    waterAwaitingHome = waterAwaitingLimit = waterAwaitingTransfer = NO;
    waterRequestToken++;
    [self recordStage:[NSString stringWithFormat:@"浇水 · 任务结束：%@", reason]];
    waterQueue = nil;
    waterCurrentUserId = nil;
    waterCurrentBizNo = nil;
    if (!collectAfterLaunchWater) return;
    collectAfterLaunchWater = NO;
    if (!self.enableAutoCollect || !self.jsBridge) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self recordStage:@"蚂蚁森林自动浇水结束，开始自动收取"];
        [self autoCollectBubbles];
    });
}

- (void)waterSendRPC:(NSString *)operation body:(NSDictionary *)body {
    if (!self.jsBridge) { [self waterStopWithReason:@"H5 Bridge 未连接"]; return; }
    NSString *timestamp = [NSString stringWithFormat:@"%ld", (long)(NSDate.date.timeIntervalSince1970 * 1000)];
    NSString *callback = [NSString stringWithFormat:@"water_%@.%@", timestamp, [AntForestManager getNumberRandom:12]];
    NSDictionary *data = @{ @"handlerName": @"rpc", @"data": @{ @"operationType": operation, @"headers": @{ @"source": @"chInfo_ch_appcenter__chsub_9patch", @"ags-source": @"chInfo_ch_appcenter__chsub_9patch" }, @"requestData": @[body], @"getResponse": @YES }, @"callbackId": callback };
    NSString *queue = waterJSONString(@[data]);
    if (!queue.length) { [self waterStopWithReason:@"请求编码失败"]; return; }
    NSString *url = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%3D3194732";
    [self.jsBridge _doFlushMessageQueue:queue url:url];
}

- (void)waterRequestFriendHome {
    NSUInteger requestToken = ++waterRequestToken;
    waterAwaitingHome = YES;
    waterAwaitingLimit = waterAwaitingTransfer = NO;
    NSDictionary *body = @{ @"userId": waterCurrentUserId, @"version": @"20241025", @"source": @"chInfo_ch_appcenter__chsub_9patch", @"fromAct": @"TAKE_LOOK", @"configVersionMap": @{ @"wateringBubbleConfig": @"0" }, @"skipWhackMole": @NO, @"activityParam": @{}, @"currentEnergy": @99999999, @"currentVitalityAmount": @8888888 };
    [self waterSendRPC:@"alipay.antforest.forest.h5.queryFriendHomePage" body:body];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!waterRunning || requestToken != waterRequestToken || !waterAwaitingHome) return;
        if (waterRetryCount++ == 0) { [self waterRequestFriendHome]; return; }
        [self waterFinishCurrentFriendWithStatus:@"好友主页回包超时，已跳过"];
    });
}

- (void)waterRequestLimit {
    NSUInteger requestToken = ++waterRequestToken;
    waterAwaitingHome = NO;
    waterAwaitingLimit = YES;
    waterRetryCount = 0;
    [self waterSendRPC:@"alipay.antforest.forest.h5.queryMiscInfo" body:@{ @"queryBizType": @"waterLimit", @"source": @"SELF_HOME", @"targetUserId": waterCurrentUserId, @"version": @"20230501" }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!waterRunning || requestToken != waterRequestToken || !waterAwaitingLimit) return;
        if (waterRetryCount++ == 0) { [self waterRequestLimit]; return; }
        [self waterFinishCurrentFriendWithStatus:@"浇水限额回包超时，已跳过"];
    });
}

- (void)waterTransferOnce {
    NSUInteger requestToken = ++waterRequestToken;
    waterAwaitingLimit = NO;
    waterAwaitingTransfer = YES;
    // 严格对齐 Sesame-GR AntForestRpcCall.transferEnergy：
    // extInfo.sendChat 必须为 "Y" / "N"（而非 "true"/"false"），from 为 "friendIndex"，bizNo 拼接 UUID，仅发单次 transferEnergy 杜绝重放与好友串号
    NSDictionary *extInfoDict = @{
        @"sendChat": self.waterReminderEnabled ? @"Y" : @"N"
    };
    NSString *uniqueBizNo = [NSString stringWithFormat:@"%@%@", waterCurrentBizNo ?: @"", [[NSUUID UUID] UUIDString]];
    NSDictionary *body = @{
        @"bizNo": uniqueBizNo,
        @"energyId": @(self.waterEnergyId),
        @"extInfo": extInfoDict,
        @"from": @"friendIndex",
        @"source": @"chInfo_ch_appcenter__chsub_9patch",
        @"targetUser": waterCurrentUserId,
        @"transferType": @"WATERING",
        @"version": @"20241025"
    };
    [self recordStage:[NSString stringWithFormat:@"浇水 · 诊断：请求第 %lu/%lu 次浇水（提醒=%@）", (unsigned long)(waterSucceededCount + 1), (unsigned long)waterTargetCount, self.waterReminderEnabled ? @"开" : @"关"]];
    [self waterSendRPC:@"alipay.antmember.forest.h5.transferEnergy" body:body];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!waterRunning || requestToken != waterRequestToken || !waterAwaitingTransfer) return;
        if (waterTransferRetryCount++ == 0) {
            waterAwaitingTransfer = NO;
            waterRetryCount = 0;
            [self recordStage:@"浇水 · 收取回包超时，重新获取好友凭据后重试"];
            [self waterRequestFriendHome];
            return;
        }
        [self waterFinishCurrentFriendWithStatus:[NSString stringWithFormat:@"第 %lu 次浇水未确认，已跳过", (unsigned long)(waterSucceededCount + 1)]];
    });
}

- (void)waterStartNextFriend {
    if (!waterRunning) return;
    if (waterQueueIndex >= waterQueue.count) { [self waterStopWithReason:[NSString stringWithFormat:@"%@完成", waterRunReason ?: @"浇水"]]; return; }
    waterCurrentUserId = waterQueue[waterQueueIndex];
    if (!waterCurrentUserId.length || [waterCurrentUserId isEqualToString:self.myUserId]) { [self waterFinishCurrentFriendWithStatus:@"无效好友，已跳过"]; return; }
    NSInteger done = [waterDailyCounts()[waterCurrentUserId] integerValue];
    NSInteger remaining = MAX(0, 3 - done);
    if (!remaining) { [self waterFinishCurrentFriendWithStatus:@"今日已浇满 3 次，已跳过"]; return; }
    waterTargetCount = (NSUInteger)remaining;
    waterSucceededCount = 0;
    waterRetryCount = 0;
    waterTransferRetryCount = 0;
    [self waterRequestFriendHome];
}

- (void)startWateringSelectedFriendsWithReason:(NSString *)reason {
    if (waterRunning) { [self recordStage:@"浇水 · 当前任务仍在执行"]; return; }
    NSArray *friends = [[NSOrderedSet orderedSetWithArray:self.waterFriendIds ?: @[]].array filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *uid, __unused NSDictionary *bindings) { return uid.length > 0; }]];
    if (!friends.count) { [self recordStage:@"浇水 · 未选择好友"]; return; }
    if (!self.jsBridge) { [self recordStage:@"浇水 · H5 Bridge 未连接"]; return; }
    waterRunning = YES;
    waterQueue = friends;
    waterQueueIndex = 0;
    waterRunReason = reason ?: @"手动浇水";
    [self recordStage:[NSString stringWithFormat:@"浇水 · %@开始：%lu 位好友，%ld g，每人补足至每日 3 次", waterRunReason, (unsigned long)friends.count, (long)self.waterGrams]];
    [self waterStartNextFriend];
}

- (void)startLaunchWateringThenCollect {
    BOOL shouldCollect = self.enableAutoCollect;
    if (waterLaunchAttempted) {
        if (shouldCollect) [self autoCollectBubbles];
        return;
    }
    waterLaunchAttempted = YES;
    if (waterRunning) {
        [self recordStage:@"蚂蚁森林自动浇水跳过：已有浇水任务运行中"];
        if (shouldCollect) [self autoCollectBubbles];
        return;
    }
    if (!self.waterFriendIds.count) {
        [self recordStage:@"蚂蚁森林自动浇水跳过：未选择好友"];
        if (shouldCollect) [self autoCollectBubbles];
        return;
    }
    collectAfterLaunchWater = shouldCollect;
    [self startWateringSelectedFriendsWithReason:@"蚂蚁森林自动浇水"];
}

- (void)handleWaterResponse:(id)args {
    if (!waterRunning || ![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *resData = [args[@"resData"] isKindOfClass:NSDictionary.class] ? args[@"resData"] : args;
    if (![resData isKindOfClass:NSDictionary.class]) return;
    if (waterAwaitingHome) {
        // 严格校验回包是否属于当前正在浇水的目标好友，杜绝并发扫描回包篡改 bizNo 引发串号！
        if (resData[@"friendRanking"] || resData[@"totalDatas"] || resData[@"taskInfoList"] || resData[@"antOceanTaskVOList"] || resData[@"subFarmVO"] || args[@"contactsDicArray"]) {
            return;
        }
        NSDictionary *ue = [resData[@"userEnergy"] isKindOfClass:NSDictionary.class] ? resData[@"userEnergy"] : nil;
        NSDictionary *ub = [resData[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"userBaseInfo"] : nil;
        NSString *respUid = [NSString stringWithFormat:@"%@", ue[@"userId"] ?: (ub[@"userId"] ?: (resData[@"userId"] ?: @""))];
        if (!respUid.length || ![respUid isEqualToString:waterCurrentUserId]) {
            return;
        }
        NSString *bizNo = [resData[@"bizNo"] isKindOfClass:NSString.class] ? resData[@"bizNo"] : ([waterFindValue(resData, @"bizNo", 0) isKindOfClass:NSString.class] ? waterFindValue(resData, @"bizNo", 0) : nil);
        if (!bizNo.length) return;
        waterCurrentBizNo = bizNo;
        [self recordStage:@"浇水 · 已获取好友主页凭据"];
        [self waterRequestLimit];
        return;
    }
    if (waterAwaitingLimit) {
        if (!waterFindValue(resData, @"waterLimit", 0)) return;
        [self recordStage:@"浇水 · 已通过浇水限额校验"];
        [self waterTransferOnce];
        return;
    }
    if (!waterAwaitingTransfer) return;
    // 严格排除非 transferEnergy 的并发回包，杜绝将扫描/庄园/海洋回包误判为浇水成功或串号！
    if (resData[@"bubbles"] || resData[@"wateringBubbles"] || resData[@"friendRanking"] || resData[@"totalDatas"] ||
        resData[@"taskInfoList"] || resData[@"antOceanTaskVOList"] || resData[@"subFarmVO"] || resData[@"farmVO"] ||
        resData[@"seaAreaVOs"] || resData[@"moleInfo"] || resData[@"difficultyInfo"] || resData[@"waterLimit"] ||
        args[@"contactsDicArray"] || (resData[@"resultCode"] == nil && resData[@"success"] == nil)) {
        return;
    }
    [self recordStage:[NSString stringWithFormat:@"浇水 · 诊断：收取回包 %@", waterResponseSummary(args)]];
    if (!waterResponseSucceeded(args)) {
        NSString *code = waterResponseCode(args);
        if ([code isEqualToString:@"WATERING_TIMES_LIMIT"]) {
            NSMutableDictionary *counts = waterDailyCounts();
            counts[waterCurrentUserId] = @3;
            saveWaterDailyCounts(counts);
            [self waterFinishCurrentFriendWithStatus:@"服务端确认今日已浇满 3 次，已跳过"];
            return;
        }
        if ([code isEqualToString:@"WATER_NOT_GET_LOCK"] || [code isEqualToString:@"PARAM_ILLEGAL"]) {
            waterAwaitingTransfer = NO;
            waterRequestToken++;
            if (waterTransferRetryCount++ == 0) {
                NSTimeInterval delay = [code isEqualToString:@"WATER_NOT_GET_LOCK"] ? 2.0 : kWaterTransferCooldown;
                [self recordStage:[NSString stringWithFormat:@"浇水 · %@，%.0f 秒后重新获取凭据重试", [code isEqualToString:@"WATER_NOT_GET_LOCK"] ? @"服务端限流" : @"服务端参数异常", delay]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (waterRunning && !waterAwaitingHome && !waterAwaitingLimit && !waterAwaitingTransfer) [self waterRequestFriendHome];
                });
                return;
            }
            [self waterFinishCurrentFriendWithStatus:[NSString stringWithFormat:@"第 %lu 次浇水被服务端拒绝（%@），已跳过", (unsigned long)(waterSucceededCount + 1), code]];
            return;
        }
        if (waterResponseInsufficient(args)) [self waterStopWithReason:@"能量不足"];
        return;
    }
    waterAwaitingTransfer = NO;
    waterRetryCount = 0;
    waterTransferRetryCount = 0;
    waterSucceededCount++;
    NSMutableDictionary *counts = waterDailyCounts();
    counts[waterCurrentUserId] = @([counts[waterCurrentUserId] integerValue] + 1);
    saveWaterDailyCounts(counts);
    [self recordStage:[NSString stringWithFormat:@"浇水 · %@：成功 %lu/%lu，%ld g%@", [self waterDisplayNameForUser:waterCurrentUserId], (unsigned long)waterSucceededCount, (unsigned long)waterTargetCount, (long)self.waterGrams, self.waterReminderEnabled ? @"（已发送提醒）" : @""]];
    if (waterSucceededCount >= waterTargetCount) [self waterFinishCurrentFriendWithStatus:@"本次完成"];
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kWaterTransferCooldown * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (waterRunning) [self waterRequestFriendHome]; });
}

- (void)refreshWaterFriends {
    // 保留现有列表直到总能量榜回包到达，避免刷新中途清空导致好友串号或短暂空白
    waterFriendRefreshPending = YES;
    [self queryTotalRank];
    [self ensureFriendProfilesLoaded];
    [self recordStage:@"浇水 · 已请求刷新好友列表与全量昵称/头像"];
}

- (void)startScheduledWaterTimer {
    [self.scheduledWaterTimer invalidate];
    self.scheduledWaterTimer = [NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(checkScheduledWater) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.scheduledWaterTimer forMode:NSRunLoopCommonModes];
    [self checkScheduledWater];
}

- (void)checkScheduledWater {
    if (!self.enableAutoWater) return;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init]; formatter.dateFormat = @"HH:mm";
    NSString *time = [formatter stringFromDate:NSDate.date];
    if (![self.waterScheduledTimes containsObject:time]) return;
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    NSString *minute = [formatter stringFromDate:NSDate.date];
    if ([lastWaterScheduledMinute isEqualToString:minute]) return;
    lastWaterScheduledMinute = minute;
    [self startWateringSelectedFriendsWithReason:@"定时浇水"];
}

- (void)updateWaterFriendListFromResponse:(NSDictionary *)dict {
    NSArray *contacts = [dict[@"contactsDicArray"] isKindOfClass:NSArray.class] ? dict[@"contactsDicArray"] : nil;
    if (contacts.count) {
        for (NSDictionary *contact in contacts) {
            NSString *uid = [AntForestManager extractUserIdFromDictionary:contact];
            if (uid.length) [self mergeContactInfo:contact forUserId:uid];
        }
    }
    if (!waterFriendRefreshPending) return;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;
    if (!resData) return;
    // 严格隔离非总榜数据（PK榜/周榜/海洋榜/庄园榜），防止覆盖好友总榜导致串号
    if (resData[@"pkRanking"] || resData[@"pkDatas"] || resData[@"energyChallengeRank"] ||
        resData[@"currentEnergyPvpBattleRecord"] || resData[@"seaAreaVOs"] || resData[@"subFarmVO"] ||
        [[NSString stringWithFormat:@"%@", resData[@"periodType"] ?: @""] isEqualToString:@"week"]) {
        return;
    }
    NSArray *rankings = [resData[@"totalDatas"] isKindOfClass:NSArray.class] ? resData[@"totalDatas"] : nil;
    if (!rankings.count) rankings = [resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] : nil;
    if (!rankings.count) return;
    NSMutableDictionary *nextRank = [NSMutableDictionary dictionary];
    for (NSDictionary *ranking in rankings) {
        if (![ranking isKindOfClass:NSDictionary.class]) continue;
        NSString *uid = [AntForestManager extractUserIdFromDictionary:ranking];
        if (uid.length) {
            nextRank[uid] = ranking[@"rank"] ?: @0;
            [self mergeContactInfo:ranking forUserId:uid];
        }
    }
    if (nextRank.count > 0) {
        @synchronized(self) {
            [self.friendsRank addEntriesFromDictionary:nextRank];
        }
    }
    NSDictionary *fnSnap = nil;
    @synchronized(self) { fnSnap = [self.friendsName copy]; }
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:fnSnap requiringSecureCoding:NO error:nil];
    if (data) {
        [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"friendsName"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
    waterFriendRefreshPending = NO;
    [self ensureFriendProfilesLoaded];
    [self recordStage:[NSString stringWithFormat:@"浇水 · 好友列表刷新完成：%lu 位", (unsigned long)self.friendsRank.count]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"WaterFriendListUpdated" object:nil];
}

- (void)releaseSelfPriorityForCycle:(NSUInteger)cycle reason:(NSString *)reason {
    if (!selfPriorityPending || selfPriorityCycle != cycle) return;
    selfPriorityPending = NO;
    NSArray<NSString *> *friendIds = deferredFriendRankIds.copy;
    [deferredFriendRankIds removeAllObjects];
    deferredRankedFriendIds = nil;
    [self recordStage:[NSString stringWithFormat:@"本人优先完成，开始好友扫描（%@）", reason]];
    for (NSString *friendId in friendIds) {
        dispatch_async(globalSerialQueueQuery, ^{
            [self queryFriendsBubbles:friendId];
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.enableAutoCollect && cycle == collectionCycle && self.isScanRunning) {
            [self startTakeLookContinuation];
        }
    });
}

+ (NSLock*)sharedLock {
    static NSLock *sharedLock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedLock = [[NSLock alloc] init];
    });
    return sharedLock;
}

- (void)recordStage:(NSString *)stage {
    if (!stage.length) return;
    if ([stage hasPrefix:@"诊断 ·"]) {
        NSLog(@"[AntForestPort][Diag] %@", stage);
        return;
    }
    NSString *cleanStage = stage;
    if ([cleanStage hasPrefix:@"收取 · "]) {
        cleanStage = [cleanStage substringFromIndex:@"收取 · ".length];
    } else if ([cleanStage hasPrefix:@"收取 ·"]) {
        cleanStage = [cleanStage substringFromIndex:@"收取 ·".length];
    }
    if (self.logRecord) [self addLog:[NSString stringWithFormat:@"%@\n%@", getCurrentDateTimeString(), cleanStage]];
}

static NSMutableArray<NSString *> *patrolProbeLogs = nil;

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

+ (BOOL)isManorURL:(NSURL *)url {
    if (!url) return NO;
    NSString *text = [url.absoluteString lowercaseString];
    if ([text containsString:@"180020010001247580"] || [text containsString:@"home.html"]) return NO; // 森林首页
    if ([text containsString:@"180020010001263018"] || [text containsString:@"68687599"] || [text containsString:@"babafarm"] || [text containsString:@"alipayfarm"]) return NO; // 芭芭农场
    if ([text containsString:@"2021003115672468"] || [text containsString:@"antocean"]) return NO; // 神奇海洋
    return [text containsString:@"66666674"] ||
           [text containsString:@"2017090512380701"] ||
           [text containsString:@"antfarm"] ||
           [text containsString:@"ant_farm"];
}

+ (BOOL)isManorResponse:(id)value {
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dict = (NSDictionary *)value;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : dict;
    
    // 明确的森林与农场回包，绝不当做庄园处理！
    if (dict[@"bubbles"] || resData[@"bubbles"] ||
        dict[@"wateringBubbles"] || resData[@"wateringBubbles"] ||
        dict[@"totalDatas"] || resData[@"totalDatas"] ||
        dict[@"friendRanking"] || resData[@"friendRanking"] ||
        dict[@"combineHandlerVOMap"] || resData[@"combineHandlerVOMap"] ||
        dict[@"limitedTimeChallenge"] || resData[@"limitedTimeChallenge"] ||
        dict[@"manureFactory"] || resData[@"manureFactory"] ||
        dict[@"subplotsActivityList"] || resData[@"subplotsActivityList"]) {
        return NO;
    }
    
    NSString *opType = [NSString stringWithFormat:@"%@", (dict[@"operationType"] ?: resData[@"operationType"]) ?: @""];
    if ([opType containsString:@"com.alipay.antfarm"] || [opType containsString:@"antfarm."] || [opType containsString:@"dadaDaily"]) return YES;
    
    // 庄园进入主页/好友排行/答题/雇佣/赶鸡/装扮抽抽乐核心结构
    NSString *cbId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
    if ([cbId containsString:@"rpc_manor_"]) return YES;
    if (resData[@"subFarmVO"] || dict[@"subFarmVO"] || resData[@"farmVO"] || dict[@"farmVO"] ||
        resData[@"drawMachineActivity"] || dict[@"drawMachineActivity"] ||
        resData[@"drawMachinePrize"] || dict[@"drawMachinePrize"] ||
        resData[@"otherDrawMachineActivityIds"] || dict[@"otherDrawMachineActivityIds"] ||
        (resData[@"drawTimes"] != nil && !resData[@"drawAsset"] && !resData[@"drawActivity"] && !resData[@"drawEntranceVO"]) ||
        (resData[@"question"] && [resData[@"question"] isKindOfClass:NSDictionary.class] && resData[@"question"][@"label"]) ||
        (resData[@"rankingList"] && resData[@"hasNext"] != nil) ||
        resData[@"hireAnimalId"] != nil ||
        resData[@"reduceFoodNum"] != nil ||
        resData[@"hitLossFood"] != nil ||
        resData[@"finalFoodStorage"] != nil ||
        (resData[@"memo"] != nil && [resData[@"memo"] isKindOfClass:NSString.class] && ([resData[@"memo"] containsString:@"雇佣"] || [resData[@"memo"] containsString:@"小鸡"] || [resData[@"memo"] containsString:@"庄园"]))) {
        return YES;
    }
    if (resData[@"dynamicGlobalConfig"] || dict[@"dynamicGlobalConfig"]) {
        return YES;
    }
    if (resData[@"farmTaskList"] || dict[@"farmTaskList"]) {
        return YES;
    }
    if (resData[@"antfarmP2POfflineTime"] || dict[@"antfarmP2POfflineTime"]) {
        return YES;
    }
    return NO;
}

- (void)recordProbeLog:(NSString *)log {
#if !ENABLE_PROBE_LOGS
    return;
#else
    if (!log.length) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        patrolProbeLogs = [NSMutableArray array];
    });
    NSString *timeStr = getCurrentDateTimeString();
    NSString *entry = [NSString stringWithFormat:@"[%@] %@", timeStr, log];
    @synchronized (patrolProbeLogs) {
        [patrolProbeLogs addObject:entry];
        if (patrolProbeLogs.count > 500) {
            [patrolProbeLogs removeObjectAtIndex:0];
        }
    }
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        @try {
            NSString *docPath = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            NSString *filePath = [docPath stringByAppendingPathComponent:@"AntForestPatrolProbe.log"];
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:filePath];
            if (!handle) {
                [[NSFileManager defaultManager] createFileAtPath:filePath contents:nil attributes:nil];
                handle = [NSFileHandle fileHandleForWritingAtPath:filePath];
            }
            [handle seekToEndOfFile];
            [handle writeData:[[entry stringByAppendingString:@"\n\n"] dataUsingEncoding:NSUTF8StringEncoding]];
            [handle closeFile];
        } @catch (NSException *e) {}
    });
#endif
}

- (void)clearProbeLogs {
    @synchronized (patrolProbeLogs) {
        [patrolProbeLogs removeAllObjects];
    }
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        @try {
            NSString *docPath = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            NSString *filePath = [docPath stringByAppendingPathComponent:@"AntForestPatrolProbe.log"];
            [[NSFileManager defaultManager] removeItemAtPath:filePath error:nil];
        } @catch (NSException *e) {}
    });
}

- (NSArray<NSString *> *)probeRecords {
#if !ENABLE_PROBE_LOGS
    return @[];
#else
    @synchronized (patrolProbeLogs) {
        if (patrolProbeLogs.count > 0) {
            return [patrolProbeLogs copy];
        }
    }
    @try {
        NSString *docPath = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *filePath = [docPath stringByAppendingPathComponent:@"AntForestPatrolProbe.log"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:filePath]) {
            NSString *content = [NSString stringWithContentsOfFile:filePath encoding:NSUTF8StringEncoding error:nil];
            if (content.length) {
                NSArray *lines = [content componentsSeparatedByString:@"\n\n"];
                NSMutableArray *res = [NSMutableArray array];
                for (NSString *l in lines) {
                    NSString *trim = [l stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (trim.length) [res addObject:trim];
                }
                return res;
            }
        }
    } @catch (NSException *e) {}
    return @[];
#endif
}

static dispatch_source_t sBackgroundPulseTimer = nil;

-(void)ensureBackgroundPulseTimer {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_t queue = dispatch_queue_create("com.antforest.backgroundPulse", DISPATCH_QUEUE_SERIAL);
        sBackgroundPulseTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        // 每 5 秒脉冲一次，在真后台与 RunLoop 挂起时也能精准守候整秒翻转与超时看门狗
        dispatch_source_set_timer(sBackgroundPulseTimer, dispatch_time(DISPATCH_TIME_NOW, 0), 5 * NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(sBackgroundPulseTimer, ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf checkScheduledCollect];
                [weakSelf checkScanDeadlockWatchdog];
            });
        });
        dispatch_resume(sBackgroundPulseTimer);
    });
}

-(void)checkScanDeadlockWatchdog {
    if (self.isScanRunning) {
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (self.lastScanStartTime > 0 && now - self.lastScanStartTime > 35.0) {
            [self recordStage:@"诊断 · 后台看门狗发现扫描超时（>35s），强制解除锁死"];
            self.isScanRunning = NO;
            takeLookRunning = NO;
            takeLookWaitingForFriend = NO;
            takeLookCurrentFriendId = nil;
            selfPriorityPending = NO;
        }
    }
}

-(void)startAutoCollectTimerWithInterval:(NSTimeInterval)interval{
    if (interval <= 0) {
        interval = 300;
    }
    if (self.autoCollectTimer.isValid && self.collectInterval == interval) {
        return;
    }
    [self.autoCollectTimer invalidate];
    self.autoCollectTimer = nil;
    self.collectInterval = interval;
    self.failedTimes = 0; //每次重新启动定时器时 失败次数均要置 0
    [self recordStage:[NSString stringWithFormat:@"后台循环已启动（%ld 分钟）", (long)MAX(1, interval / 60)]];
    
    // 使用 NSRunLoopCommonModes 防止界面交互或真后台模式切换时定时器冻结
    self.autoCollectTimer = [NSTimer timerWithTimeInterval:interval
                                                    target:self
                                                  selector:@selector(autoCollectBubbles)
                                                  userInfo:nil
                                                   repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.autoCollectTimer forMode:NSRunLoopCommonModes];
    [self ensureBackgroundPulseTimer];
    [self.autoCollectTimer fire];
}

-(void)stopAutoCollectTimer {
    [self.autoCollectTimer invalidate];
    self.autoCollectTimer = nil;
}

-(void)startScheduledCollectTimer {
    [self.scheduledCollectTimer invalidate];
    // 提升为 1.0 秒高频轮询，精准命中整点 00 秒（无缝秒级抢跑）
    self.scheduledCollectTimer = [NSTimer timerWithTimeInterval:1.0
                                                         target:self
                                                       selector:@selector(checkScheduledCollect)
                                                       userInfo:nil
                                                        repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.scheduledCollectTimer forMode:NSRunLoopCommonModes];
    [self ensureBackgroundPulseTimer];
    [self checkScheduledCollect];
}

-(void)checkAndResetTodayEnergyIfNeeded {
    NSString *today = getCurrentDateString();
    if (!today.length) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *savedDate = [defaults stringForKey:@"todayCollectedEnergyDate"];
    if (!savedDate.length || ![savedDate isEqualToString:today]) {
        BOOL hadEnergy = (self.todayCollectedEnergy != 0 || [defaults integerForKey:@"todayCollectedEnergy"] != 0);
        self.todayCollectedEnergy = 0;
        [defaults setInteger:0 forKey:@"todayCollectedEnergy"];
        [defaults setObject:today forKey:@"todayCollectedEnergyDate"];
        if (savedDate.length) {
            [defaults removeObjectForKey:@"oceanLimitReachedToday"];
            [defaults removeObjectForKey:@"oceanCleanedFriendsToday"];
            @synchronized (self) {
                if (recordedCollectedBubbles) [recordedCollectedBubbles removeAllObjects];
                if (pendingCollectBubbles) [pendingCollectBubbles removeAllObjects];
                if (todayCollectedAnimalKeys) [todayCollectedAnimalKeys removeAllObjects];
            }
        }
        [defaults synchronize];
        if (hadEnergy || savedDate.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:@"LogUpdated" object:nil];
            });
        }
    }
}

-(void)collectMaturedWaitingBubbles {
    @try {
        if (!self.enableAutoCollect || !self.jsBridge) return;
        NSTimeInterval nowSec = [[NSDate date] timeIntervalSince1970];
        if (self.lastPkInteractionTime > 0 && (nowSec - self.lastPkInteractionTime < 25.0)) return;
        long long nowMs = (long long)(nowSec * 1000.0);
        NSMutableArray<NSDictionary *> *maturedList = [NSMutableArray array];
        BOOL didMutate = NO;
        @synchronized (self) {
            if (![self.friendsBubbles isKindOfClass:NSMutableDictionary.class] || !self.friendsBubbles.count) return;
            NSArray *userIds = [self.friendsBubbles.allKeys copy];
            for (id rawUid in userIds) {
                NSString *uid = [rawUid isKindOfClass:NSString.class] ? (NSString *)rawUid : ([rawUid respondsToSelector:@selector(stringValue)] ? [rawUid stringValue] : [NSString stringWithFormat:@"%@", rawUid ?: @""]);
                id entry = self.friendsBubbles[rawUid];
                if (![entry isKindOfClass:NSDictionary.class] || !uid.length) {
                    [self.friendsBubbles removeObjectForKey:rawUid];
                    didMutate = YES;
                    continue;
                }
                NSDictionary *entryDict = (NSDictionary *)entry;
                NSMutableDictionary *userBubbles = [NSMutableDictionary dictionaryWithCapacity:entryDict.count];
                NSArray *bids = [entryDict.allKeys copy];
                BOOL userMutated = NO;
                for (id rawBid in bids) {
                    id overTimeObj = entryDict[rawBid];
                    NSString *bid = [rawBid isKindOfClass:NSString.class] ? (NSString *)rawBid : ([rawBid respondsToSelector:@selector(stringValue)] ? [rawBid stringValue] : [NSString stringWithFormat:@"%@", rawBid ?: @""]);
                    if (![rawBid isKindOfClass:NSString.class]) {
                        userMutated = YES;
                    }
                    long long overTimeMs = [overTimeObj respondsToSelector:@selector(longLongValue)] ? [overTimeObj longLongValue] : 0;
                    if (overTimeMs <= 0 || (nowMs - overTimeMs > 3600000)) {
                        userMutated = YES;
                    } else if (nowMs >= overTimeMs) {
                        userMutated = YES;
                        if (uid.length && bid.length) {
                            [maturedList addObject:@{@"userId": uid, @"bubbleId": bid}];
                        }
                    } else if (bid.length) {
                        userBubbles[bid] = @(overTimeMs);
                    }
                }
                if (![rawUid isKindOfClass:NSString.class]) {
                    [self.friendsBubbles removeObjectForKey:rawUid];
                    userMutated = YES;
                }
                if (userBubbles.count > 0) {
                    if (userMutated || entryDict.count != userBubbles.count) {
                        self.friendsBubbles[uid] = userBubbles;
                        didMutate = YES;
                    }
                } else {
                    [self.friendsBubbles removeObjectForKey:rawUid];
                    didMutate = YES;
                }
            }
        }
        if (didMutate) {
            NSDictionary *snapshot = nil;
            @synchronized (self) {
                snapshot = [self.friendsBubbles copy];
            }
            if (snapshot) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:snapshot requiringSecureCoding:NO error:nil];
                    if (data) {
                        [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"friendsBubbles"];
                    }
                });
            }
        }
        if (maturedList.count > 0) {
            NSMutableSet<NSString *> *queriedUsers = [NSMutableSet set];
            for (NSDictionary *item in maturedList) {
                NSString *uid = item[@"userId"];
                NSString *bid = item[@"bubbleId"];
                if (![uid isKindOfClass:NSString.class] || !uid.length || ![bid isKindOfClass:NSString.class] || !bid.length) continue;
                NSString *friendName = [self friendDisplayNameForUser:uid];
                NSString *targetDesc = [uid isEqualToString:self.myUserId] ? @"自己" : [NSString stringWithFormat:@"好友“%@”", friendName];
                [self recordStage:[NSString stringWithFormat:@"⚡️ 蹲点秒收：%@的等待能量球已到点成熟，立即触发毫秒级抢收！", targetDesc]];
                dispatch_async(globalSerialQueueCollect, ^{
                    [[AntForestManager sharedInstance] collectBubbles:uid bubblesId:bid];
                });
                if (![queriedUsers containsObject:uid]) {
                    [queriedUsers addObject:uid];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), globalSerialQueueQuery, ^{
                        if ([uid isEqualToString:self.myUserId]) {
                            [[AntForestManager sharedInstance] queryMyBubbles];
                        } else {
                            [[AntForestManager sharedInstance] queryFriendsBubbles:uid];
                        }
                    });
                }
            }
        }
    } @catch (NSException *exception) {
        NSLog(@"[AntForestPort] collectMaturedWaitingBubbles exception: %@", exception);
    }
}

-(void)checkScheduledCollect {
    [self checkAndResetTodayEnergyIfNeeded];
    if (!self.enableAutoCollect) return;
    [self collectMaturedWaitingBubbles];
    
    NSDate *nowDate = [NSDate date];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"HH:mm";
    NSString *time = [formatter stringFromDate:nowDate];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    NSString *minute = [formatter stringFromDate:nowDate];
    
    BOOL isScheduledTime = self.enableScheduledCollect && [self.scheduledTimes containsObject:time];
    // 特别强化：早 07:00 ~ 07:30 作为蚂蚁森林全局能量成熟爆发黄金期，07:00 准点极速冲刺，并在 07:00~07:30 期间自动高频多波次补扫
    BOOL is7AmExact = [time isEqualToString:@"07:00"];
    BOOL isMorningPeakWave = NO;
    if ([time hasPrefix:@"07:"]) {
        NSInteger minVal = [[time substringFromIndex:3] integerValue];
        if (minVal > 0 && minVal <= 30 && !self.isScanRunning) {
            NSTimeInterval elapsedSinceLast = lastCollectStartedAt ? [nowDate timeIntervalSinceDate:lastCollectStartedAt] : 999.0;
            if ((minVal % 2 == 0 && elapsedSinceLast >= 60.0) || elapsedSinceLast >= 110.0) {
                isMorningPeakWave = YES;
            }
        }
    }
    
    if (!isScheduledTime && !is7AmExact && !isMorningPeakWave) return;
    if ([lastScheduledMinute isEqualToString:minute]) return;
    lastScheduledMinute = minute;
    
    if (is7AmExact) {
        [self recordStage:@"⚡️ 早间 07:00:00 黄金时段：启动全速秒级无延迟能量冲刺！"];
        [self autoCollectBubblesWithRush:YES];
    } else if (isMorningPeakWave) {
        [self recordStage:[NSString stringWithFormat:@"⚡️ 早间黄金档（%@）：启动高频能量巡航抢收！", time]];
        [self autoCollectBubblesWithRush:YES];
    } else {
        [self recordStage:[NSString stringWithFormat:@"定时收取开始（%@）", time]];
        [self autoCollectBubblesWithRush:YES];
    }
}

NSString* getCurrentDateString() {
    // 获取当前日期
    NSDate *currentDate = [NSDate date];
    
    // 创建日期格式化器
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    
    // 设置日期格式
    [formatter setDateFormat:@"yyyy-MM-dd"];
    
    // 返回格式化后的日期字符串
    return [formatter stringFromDate:currentDate];
}

NSString* getCurrentDateTimeString() {
    // 获取当前日期
    NSDate *currentDate = [NSDate date];
    
    // 创建日期格式化器
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    
    // 设置日期格式
    [formatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
    
    // 返回格式化后的日期字符串
    return [formatter stringFromDate:currentDate];
}


+(NSString*)getNumberRandom:(int)count
{
    NSString *strRandom = @"";
    
    for(int i=0; i<count; i++)
    {
        strRandom = [ strRandom stringByAppendingFormat:@"%i",(arc4random() % 9)];
    }
    return strRandom;
}

static const NSTimeInterval kPkInteractionAvoidanceDuration = 8.0;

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

//随机一个有能量的好友
-(void)takeLook{
    NSString *version = @"20231208";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    __block NSArray<NSString *> *visitedFriends = nil;
    NSMutableDictionary *skipUsers = [NSMutableDictionary dictionary];
    long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
    @synchronized (self) {
        visitedFriends = takeLookRunning ? takeLookVisitedFriends.allObjects : @[];
        for (NSString *friendId in visitedFriends) {
            if (friendId.length) skipUsers[friendId] = @YES;
        }
        if (sShieldedFriendsExpireMs.count > 0) {
            NSArray<NSString *> *shieldKeys = [sShieldedFriendsExpireMs.allKeys copy];
            for (NSString *suid in shieldKeys) {
                long long expMs = [sShieldedFriendsExpireMs[suid] longLongValue];
                if (expMs > nowMs) {
                    skipUsers[suid] = @YES;
                } else {
                    [sShieldedFriendsExpireMs removeObjectForKey:suid];
                }
            }
        }
    }
    NSData *skipUsersData = [NSJSONSerialization dataWithJSONObject:skipUsers options:0 error:nil];
    NSString *skipUsersJSON = [[NSString alloc] initWithData:skipUsersData encoding:NSUTF8StringEncoding] ?: @"{}";
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_takelook_%@.%@", timeStamp, randNum];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.takeLook\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"skipUsers\":%@,\"version\":\"%@\",\"contactsStatus\":\"N\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"%@\"}]",skipUsersJSON,version,callbackId];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?__webview_options__=bc%3D3194732";
    
    if([self jsBridge]) {
        [self recordStage:[NSString stringWithFormat:@"诊断 · 请求找能量续查：已跳过 %lu 位", (unsigned long)skipUsers.count]];
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
        //FileLog(@"anthook takeLook");
    }
}

// 按“找能量”的候选顺序补扫，避免首页排行榜只返回局部好友时遗漏成熟能量。
-(void)startTakeLookContinuation {
    @synchronized (self) {
        if (takeLookRunning) return;
        takeLookRunning = YES;
        takeLookWaitingForFriend = NO;
        takeLookCurrentFriendId = nil;
        takeLookRounds = 0;
        takeLookPass = 1;
        takeLookTotalRounds = 0;
        takeLookRequestToken++;
        [takeLookVisitedFriends removeAllObjects];
    }
    [self recordStage:@"诊断 · 排行榜扫描结束，开始找能量续查"];
    [self requestNextTakeLook];
}

-(void)requestNextTakeLook {
    __block NSUInteger requestToken = 0;
    @synchronized (self) {
        if (!takeLookRunning || !self.enableAutoCollect || !self.jsBridge || takeLookTotalRounds >= kTakeLookMaxRounds) {
            NSString *reason = takeLookTotalRounds >= kTakeLookMaxRounds ? @"达到安全上限" : @"任务已停止或桥接不可用";
            takeLookRunning = NO;
            takeLookWaitingForFriend = NO;
            takeLookCurrentFriendId = nil;
            self.isScanRunning = NO;
            selfPriorityPending = NO;
            [self recordStage:[NSString stringWithFormat:@"本轮扫描结束：%@", reason]];
            return;
        }
        takeLookRounds++;
        takeLookTotalRounds++;
        takeLookWaitingForFriend = YES;
        takeLookCurrentFriendId = nil;
        requestToken = ++takeLookRequestToken;
    }
    [self takeLook];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @synchronized (self) {
            if (!takeLookRunning || !takeLookWaitingForFriend || requestToken != takeLookRequestToken) return;
            takeLookRunning = NO;
            takeLookWaitingForFriend = NO;
            takeLookCurrentFriendId = nil;
            self.isScanRunning = NO;
            selfPriorityPending = NO;
            [self recordStage:@"本轮扫描完成"];
        }
    });
}

-(BOOL)consumeTakeLookFriend:(NSString *)friendId {
    @synchronized (self) {
        if (!takeLookRunning || !takeLookWaitingForFriend) return YES;
        takeLookWaitingForFriend = NO;
        if ([takeLookVisitedFriends containsObject:friendId]) {
            if (takeLookPass < kTakeLookMaxPasses && takeLookTotalRounds < kTakeLookMaxRounds) {
                takeLookPass++;
                takeLookRounds = 0;
                takeLookCurrentFriendId = nil;
                takeLookRequestToken++;
                [takeLookVisitedFriends removeAllObjects];
                [self recordStage:[NSString stringWithFormat:@"诊断 · 服务端重复候选，开始第 %lu 轮续查", (unsigned long)takeLookPass]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    [self requestNextTakeLook];
                });
                return NO;
            }
            takeLookRunning = NO;
            takeLookWaitingForFriend = NO;
            takeLookCurrentFriendId = nil;
            self.isScanRunning = NO;
            selfPriorityPending = NO;
            [self recordStage:@"本轮扫描完成"];
            return NO;
        }
        [takeLookVisitedFriends addObject:friendId];
        takeLookCurrentFriendId = friendId;
        [self recordStage:[NSString stringWithFormat:@"诊断 · 找能量候选：第 %lu 轮第 %lu 位（累计 %lu 位）", (unsigned long)takeLookPass, (unsigned long)takeLookRounds, (unsigned long)takeLookTotalRounds]];
        
        // 关键保护：为每位找能量候选设置 3.5 秒看门狗！
        // 若该好友主页无气泡、回包丢失或挂起，自动推进至下一位，绝不陷入死锁！
        NSUInteger token = takeLookRequestToken;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @synchronized (self) {
                if (takeLookRunning && [takeLookCurrentFriendId isEqualToString:friendId] && token == takeLookRequestToken) {
                    [self recordStage:@"诊断 · 候选好友气泡查询超时或无气泡，自动推进下一位"];
                    [self advanceTakeLookForFriend:friendId];
                }
            }
        });
        
        return YES;
    }
}

-(void)advanceTakeLookForFriend:(NSString *)friendId {
    @synchronized (self) {
        if (!takeLookRunning) return;
        if (friendId.length && (!takeLookCurrentFriendId.length || ![takeLookCurrentFriendId isEqualToString:friendId])) return;
        takeLookCurrentFriendId = nil;
        takeLookWaitingForFriend = NO;
        self.lastScanStartTime = [[NSDate date] timeIntervalSince1970];
    }
    // 收取请求在全局串行队列中发送；以该队列的栅栏作为下一位候选的起点，避免与前一位的多颗气泡请求重叠。
    dispatch_async(globalSerialQueueCollect, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(350 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self recordStage:@"诊断 · 当前候选收取队列已完成，继续下一位"];
            [self requestNextTakeLook];
        });
    });
}

- (BOOL)isAnimalEnergyCollectedTodayForCode:(NSString *)code name:(NSString *)name {
    NSString *today = getCurrentDateString();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    
    // 1. 全局单日已收标记
    NSString *savedAnimalDate = [defaults stringForKey:@"todayAnimalEnergyCollectedDate"];
    if ([today isEqualToString:savedAnimalDate]) {
        return YES;
    }
    
    // 2. 按动物名/Code 维度检查
    if (code.length) {
        NSString *kCode = [NSString stringWithFormat:@"animal_%@_%@", today, code];
        if ([todayCollectedAnimalKeys containsObject:kCode] || [defaults boolForKey:kCode]) {
            return YES;
        }
    }
    if (name.length) {
        NSString *kName = [NSString stringWithFormat:@"animal_%@_%@", today, name];
        if ([todayCollectedAnimalKeys containsObject:kName] || [defaults boolForKey:kName]) {
            return YES;
        }
    }
    return NO;
}

- (void)markAnimalEnergyCollectedTodayForCode:(NSString *)code name:(NSString *)name reason:(NSString *)reason {
    NSString *today = getCurrentDateString();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:today forKey:@"todayAnimalEnergyCollectedDate"];
    
    if (!todayCollectedAnimalKeys) todayCollectedAnimalKeys = [NSMutableSet set];
    if (code.length) {
        NSString *kCode = [NSString stringWithFormat:@"animal_%@_%@", today, code];
        [todayCollectedAnimalKeys addObject:kCode];
        [defaults setBool:YES forKey:kCode];
    }
    if (name.length) {
        NSString *kName = [NSString stringWithFormat:@"animal_%@_%@", today, name];
        [todayCollectedAnimalKeys addObject:kName];
        [defaults setBool:YES forKey:kName];
    }
    [defaults synchronize];
    
    static NSTimeInterval lastLockLogTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastLockLogTime > 300.0) {
        lastLockLogTime = now;
        NSString *aName = name.length ? name : (code.length ? code : @"巡护伙伴");
        [self recordStage:[NSString stringWithFormat:@"诊断 · 保护地巡护 · %@今日能量已确认收取/不可收（%@），锁定单日防重", aName, reason ?: @"防重生效"]];
    }
}

-(void)queryUsingCreatureInfo {
    if (!self.jsBridge) return;
    // 若今日巡护动物能量已确认收取，跳过轮询，避免无意义的网络开销
    if ([self isAnimalEnergyCollectedTodayForCode:nil name:nil]) return;
    
    static NSTimeInterval lastQueryCreatureTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastQueryCreatureTime < 3.0) return;
    lastQueryCreatureTime = now;
    
    NSString *effectiveUid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *uuid = [[NSUUID UUID] UUIDString];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)[[NSDate date] timeIntervalSince1970] * 1000];
    NSString *rand = [AntForestManager getNumberRandom:15];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%3D3194732";
    
    NSString *arg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.queryUsingCreatureInfo\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"uniqueId\":\"%@\",\"targetUserId\":\"%@\",\"version\":\"20260623\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uuid, effectiveUid ?: @"", timeStamp, rand];
    [self.jsBridge _doFlushMessageQueue:arg url:arg2];
}

-(void)collectMonopolyCreatureEnergyWithCode:(NSString *)creatureCode shortDay:(NSString *)shortDay energy:(NSInteger)energy name:(NSString *)name {
    if (!self.jsBridge) return;
    NSString *code = creatureCode.length ? creatureCode : @"hongshandongwuyuan#dani";
    NSString *aName = name.length ? name : @"巡护伙伴";
    
    // 1. 核心防重：今日已锁定或已收过，严禁发送 RPC 并静默拦截
    if ([self isAnimalEnergyCollectedTodayForCode:code name:aName]) {
        static NSTimeInterval lastAnimalSkipLogTime = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - lastAnimalSkipLogTime > 300.0) {
            lastAnimalSkipLogTime = now;
            [self recordStage:[NSString stringWithFormat:@"保护地巡护：%@今日能量已收取（待明日产生）", aName]];
        }
        return;
    }
    
    NSString *sDay = shortDay;
    if (!sDay.length) {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        [df setDateFormat:@"yyyyMMdd"];
        sDay = [df stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-86400]];
    }
    
    // 2. 频次节流：对同一动物+同一 shortDay，30 秒内最多尝试一次 RPC，避免并发与高频刷屏
    NSString *attemptKey = [NSString stringWithFormat:@"%@_%@", code, sDay];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSNumber *lastAttempt = lastAnimalCollectAttemptTimes[attemptKey];
    if (lastAttempt && (now - [lastAttempt doubleValue] < 30.0)) {
        return;
    }
    lastAnimalCollectAttemptTimes[attemptKey] = @(now);
    
    NSString *energyDesc = (energy > 0) ? [NSString stringWithFormat:@"（%ldg）", (long)energy] : @"";
    [self recordStage:[NSString stringWithFormat:@"保护地巡护：正在通过官方专有接口收取%@能量%@...", aName, energyDesc]];
    
    NSString *uuid = [[NSUUID UUID] UUIDString];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)[[NSDate date] timeIntervalSince1970] * 1000];
    NSString *rand = [AntForestManager getNumberRandom:15];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%3D3194732";
    
    NSString *arg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.collectMonopolyCreatureEnergy\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"uniqueId\":\"%@\",\"creatureCode\":\"%@\",\"shortDay\":\"%@\",\"version\":\"20260623\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uuid, code, sDay, timeStamp, rand];
    [self.jsBridge _doFlushMessageQueue:arg url:arg2];
}

-(void)receiveAnimalEnergyWithPropId:(NSString *)propId propType:(NSString *)propType animalId:(NSString *)animalId energy:(NSInteger)energy name:(NSString *)name isCollected:(BOOL)isCollected {
    if ((!self.enableAutoCollect && !self.enableSelfCollect && !self.enableAutoPatrolNew) || !self.jsBridge) return;
    NSString *pType = propType ?: @"";
    NSString *aId = animalId ?: @"";
    NSString *pId = propId ?: @"";
    NSString *aName = name.length ? name : @"巡护伙伴";
    NSString *creatureCode = aId.length ? aId : (pType.length ? pType : @"hongshandongwuyuan#dani");
    
    // 如果今日已经确认成功收取完毕或入参标记已收，直接跳过并节流提示
    if (isCollected || [self isAnimalEnergyCollectedTodayForCode:creatureCode name:aName]) {
        [self markAnimalEnergyCollectedTodayForCode:creatureCode name:aName reason:@"入参或历史已收取"];
        static NSTimeInterval lastAnimalNoEnergyLogTime = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - lastAnimalNoEnergyLogTime > 300.0) { // 5分钟节流提示
            lastAnimalNoEnergyLogTime = now;
            [self recordStage:[NSString stringWithFormat:@"保护地巡护：%@今日能量已收取（待明日产生）", aName]];
        }
        return;
    }
    
    // 节流：两次尝试收取至少间隔 10 秒，避免高频并发
    static NSTimeInterval sLastAnimalAttemptTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastAnimalAttemptTime < 10.0) return;
    sLastAnimalAttemptTime = now;
    
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    [df setDateFormat:@"yyyyMMdd"];
    NSString *yesterdayShortDay = [df stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-86400]];
    NSString *todayShortDay = [df stringFromDate:[NSDate date]];
    
    // 1. 针对新版保护地巡护动物（如南京红山动物园小熊猫、大鲵），发送官方原版 alipay.antisle.monopoly.h5.collectMonopolyCreatureEnergy
    // 先发送昨日 shortDay（正常巡护结算为昨日产出）
    [self collectMonopolyCreatureEnergyWithCode:creatureCode shortDay:yesterdayShortDay energy:energy name:aName];
    
    // 延时 1000ms 发送今日 shortDay 容错（先二次检查是否已在第一发中收取锁定）
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if ([strongSelf isAnimalEnergyCollectedTodayForCode:creatureCode name:aName]) return;
        [strongSelf collectMonopolyCreatureEnergyWithCode:creatureCode shortDay:todayShortDay energy:energy name:aName];
    });
    
    // 2. 针对经典动物背包道具，发送官方原版 alipay.antforest.forest.h5.collectAnimalRobEnergy
    if (pId.length && ![pId isEqualToString:creatureCode]) {
        NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)[[NSDate date] timeIntervalSince1970] * 1000];
        NSString *rand = [AntForestManager getNumberRandom:15];
        NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%3D3194732";
        NSString *argClassic = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.collectAnimalRobEnergy\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"propId\":\"%@\",\"propType\":\"%@\",\"shortDay\":\"%@\",\"version\":\"20240322\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", pId, pType, yesterdayShortDay, timeStamp, rand];
        [self.jsBridge _doFlushMessageQueue:argClassic url:arg2];
    }
}

-(void)receiveAnimalEnergyWithPropId:(NSString *)propId propType:(NSString *)propType animalId:(NSString *)animalId {
    [self receiveAnimalEnergyWithPropId:propId propType:propType animalId:animalId energy:0 name:@"" isCollected:NO];
}

-(void)receiveAnimalPartnerEnergy {
    [self queryUsingCreatureInfo];
}

- (void)safeFlushBridge:(id)bridge message:(NSString *)msg url:(NSString *)url {
    if (!bridge || !msg.length) return;
    if ([NSThread isMainThread]) {
        if ([bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
            [bridge _doFlushMessageQueue:msg url:url];
        }
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([bridge respondsToSelector:@selector(_doFlushMessageQueue:url:)]) {
                [bridge _doFlushMessageQueue:msg url:url];
            }
        });
    }
}

static NSTimeInterval lastMyBubblesQueryTime = 0;

-(void)queryMyBubbles {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastMyBubblesQueryTime < 10.0) return;
    lastMyBubblesQueryTime = now;
    
    [self recordStage:@"请求本人首页（含赠能）"];
    [[AntForestManager sharedLock] lock];
    
    NSString *version = @"20241025";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:16];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryHomePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"%@\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"configVersionMap\":{\"wateringBubbleConfig\":\"0\"},\"skipWhackMole\":false,\"activityParam\":{}}]},\"callbackId\":\"rpc_%@.%@\"}]",version,timeStamp,randNum];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?__webview_options__=bc%3D3194732";
    
    if([self jsBridge]) {
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
        [self queryUsingCreatureInfo];
    }
    
    [NSThread sleepForTimeInterval:0.18];
    [[AntForestManager sharedLock] unlock];
}

//查询能量球
-(void)queryFriendsBubbles:(NSString*)friendId {
    [[AntForestManager sharedLock] lock];
    
    NSString *version = @"20241025";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_friend_%@.%@", timeStamp, randNum];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryFriendHomePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"userId\":\"%@\",\"version\":\"%@\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"fromAct\":\"TAKE_LOOK\",\"configVersionMap\":{\"wateringBubbleConfig\":\"0\"},\"skipWhackMole\":false,\"activityParam\":{},\"currentEnergy\":99999999,\"currentVitalityAmount\":8888888}]},\"callbackId\":\"%@\"}]",friendId,version,callbackId];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?__webview_options__=bc%3D3194732";
    
    if([self jsBridge]) {
        [self recordStage:@"诊断 · 请求好友气泡"];
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
        //FileLog(@"anthook queryFriendsBubbles: %@",friendId);
    }
    
    double randomDelay = 0.18 + (arc4random_uniform(140) / 1000.0);
    [NSThread sleepForTimeInterval:randomDelay];
    [[AntForestManager sharedLock] unlock];
}

//收集能量球
-(void)collectBubbles:(NSString*)uid bubblesId:(NSString*)bids {
    NSString *userId = [uid isKindOfClass:NSString.class] ? uid : [uid description];
    NSString *bubbleIds = [bids isKindOfClass:NSString.class] ? bids : [bids description];
    if (!self.enableAutoCollect || !userId.length || !bubbleIds.length) return;
    if (!self.myUserId.length) {
        [self recordStage:@"诊断 · 收取跳过：本人账户尚未识别"];
        return;
    }
    if ([userId isEqualToString:self.myUserId] && !self.enableSelfCollect) {
        [self recordStage:@"已跳过本人能量"];
        return;
    }
    NSString *collectKey = [NSString stringWithFormat:@"%@:%@", userId, bubbleIds];
    @synchronized (self) {
        if ([pendingCollectBubbles containsObject:collectKey]) {
            [self recordStage:@"诊断 · 收取跳过：重复气泡请求"];
            return;
        }
        [pendingCollectBubbles addObject:collectKey];
    }
    [[AntForestManager sharedLock] lock];
    NSString *version = @"20230501";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.collectEnergy\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"userId\":\"%@\",\"bubbleIds\":[%@],\"bizType\":\"\",\"fromAct\":\"TAKE_LOOK\",\"version\":\"%@\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]",userId,bubbleIds,version,timeStamp,randNum];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%3D3194732";
    if([self jsBridge]) {
        [self recordStage:[NSString stringWithFormat:@"诊断 · 请求收取能量：第 %lu 轮，待确认 %lu 笔", (unsigned long)collectionCycle, (unsigned long)pendingCollectBubbles.count]];
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
        //FileLog(@"anthook collectBubbles: %@ | [%@] ",uid,bids);
    }
    double collectRandomDelay = 0.12 + (arc4random_uniform(100) / 1000.0);
    [NSThread sleepForTimeInterval:collectRandomDelay];
    [[AntForestManager sharedLock] unlock];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @synchronized (self) {
            if (![pendingCollectBubbles containsObject:collectKey]) return;
            [pendingCollectBubbles removeObject:collectKey];
        }
    });
}

-(void)reportClickTime{
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"reportClickTime\",\"data\":{},\"callbackId\":\"reportClickTime_%@.%@\"}]",timeStamp,randNum];
    NSString *arg2 = [NSString stringWithFormat:@"https://render.alipay.com/p/yuyan/180020010001247580/home.html?caprMode=sync&__webview_options__=bc%%3D3194732"];
    if([self jsBridge]) {
        [[self jsBridge] _doFlushMessageQueue:arg1 url:arg2];
        //FileLog(@"anthook reportClickTime");
    }
}

-(void)reviveEnergy:(NSString*)uid signId:(NSString*)signId {
    if (!signId.length) return;
    [self signVitalityTask:signId sceneCode:@"ANTFOREST_ENERGY_SIGN"];
}

static NSInteger myOceanCleanCount = 0;
static NSMutableDictionary *friendOceanCleanCounts = nil;

static NSTimeInterval sOceanRiskCooldownUntil = 0;
static NSTimeInterval sLastOceanSweepTime = 0;

-(void)cleanMyOceanThoroughly {
    if (!isWithinTaskActiveHours()) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now < sOceanRiskCooldownUntil) return;
    if (!self.enableCleanOcean || (!self.jsBridge && !self.oceanBridge)) return;
    myOceanCleanCount = 0;
    [self cleanMyOcean];
}

//清理自己的海域
-(void)cleanMyOcean{
    if (!isWithinTaskActiveHours()) return;
    if (!self.myUserId.length) return;
    self.lastCleanedOceanUserId = self.myUserId;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *randNum2=[AntForestManager getNumberRandom:16];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_ocean_%@.%@", timeStamp, randNum2];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.cleanOcean\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"cleanedUserId\":\"%@\",\"userId\":\"%@\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\"}],\"appName\":\"antocean\",\"facadeName\":\"InteractController\",\"methodName\":\"cleanOcean\",\"getResponse\":true},\"callbackId\":\"%@\"}]",self.myUserId,self.myUserId,timeStamp,randNum,callbackId];
    id bridge = self.oceanBridge ?: self.jsBridge;
    NSString *arg2 = (bridge == self.oceanBridge && self.oceanH5Url.length) ? self.oceanH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://2021003115672468.h5app.alipay.com/www/index.html");
    if (bridge == self.jsBridge) {
        arg2 = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    }
    if(bridge) {
        [bridge _doFlushMessageQueue:arg1 url:arg2];
    }
}

//清理朋友的海域（对齐 Sesame-GR：先 queryFriendPage 再 cleanFriendOcean）
-(void)cleanFriendsOcean:(NSString*)uid{
    if (!isWithinTaskActiveHours()) return;
    if (!uid.length) return;
    self.lastCleanedOceanUserId = uid;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *randNum2=[AntForestManager getNumberRandom:16];
    NSString *callbackIdPage = [NSString stringWithFormat:@"rpc_af_silent_ocean_page_%@.%@", timeStamp, randNum];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_ocean_%@.%@", timeStamp, randNum2];
    NSString *argPage = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryFriendPage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"friendUserId\":\"%@\",\"interactFlags\":\"T\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"%@\"}]", uid, timeStamp, randNum, callbackIdPage];
    NSString *arg1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.cleanFriendOcean\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"cleanedUserId\":\"%@\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\"}],\"appName\":\"antocean\",\"facadeName\":\"InteractController\",\"methodName\":\"cleanFriendsOcean\",\"getResponse\":true},\"callbackId\":\"%@\"}]", uid, timeStamp, randNum2, callbackId];
    id bridge = self.oceanBridge ?: self.jsBridge;
    NSString *arg2 = [NSString stringWithFormat:@"https://2021003115672468.h5app.alipay.com/www/index.html?fromAct=SAIL_AWAY&userId=%@&interactFlags=&source=ANT_FOREST&__webview_options__=ttb%%3Dauto%%26pd%%3DNO%%26bc%%3D1324950",uid];
    if (bridge == self.oceanBridge && self.oceanH5Url.length) {
        arg2 = self.oceanH5Url;
    } else if (bridge == self.jsBridge) {
        arg2 = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    }
    if(bridge) {
        [bridge _doFlushMessageQueue:argPage url:arg2];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [bridge _doFlushMessageQueue:arg1 url:arg2];
        });
    }
}

-(void)queryOceanFriendList {
    if (!isWithinTaskActiveHours()) {
        static NSTimeInterval sLastSilentOceanLog = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - sLastSilentOceanLog > 1800.0) {
            sLastSilentOceanLog = now;
            [self recordStage:[NSString stringWithFormat:@"神奇海洋：当前处于静默期，海域垃圾拾取与清理等待 %@ 刷新后执行", getTaskActiveStartTimeString()]];
        }
        return;
    }
    if (!self.enableCleanOcean) return;
    NSTimeInterval nowTs = [[NSDate date] timeIntervalSince1970];
    if (nowTs < sOceanRiskCooldownUntil) return;
    sLastOceanSweepTime = nowTs;
    NSString *today = getCurrentDateString();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![[defaults stringForKey:@"oceanCleanedDate"] isEqualToString:today]) {
        [defaults setObject:today forKey:@"oceanCleanedDate"];
        [defaults setObject:@[] forKey:@"oceanCleanedFriendsToday"];
        [defaults setBool:NO forKey:@"oceanLimitReachedToday"];
    }
    if ([defaults boolForKey:@"oceanLimitReachedToday"]) return;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:15];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_ocean_rank_%@.%@", timeStamp, randNum];
    // 对齐 Sesame-GR AntOceanRpcCall.queryUserRanking：获取海洋排行榜与前 20 位好友 canClean 标记（后续批次由 fillUserFlag 分批探测）
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryUserRanking\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\"}],\"appName\":\"antocean\",\"getResponse\":true},\"callbackId\":\"%@\"}]", timeStamp, randNum, callbackId];
    id bridge = self.oceanBridge ?: self.jsBridge;
    NSString *arg2 = (bridge == self.oceanBridge && self.oceanH5Url.length) ? self.oceanH5Url : @"https://2021003115672468.h5app.alipay.com/www/index.html";
    if (bridge == self.jsBridge) {
        arg2 = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    }
    if(bridge) {
        [self recordStage:@"请求神奇海洋好友排行榜（检测可清理海域）"];
        [bridge _doFlushMessageQueue:arg1 url:arg2];
    }
}

// ----------------------------------------------------
// 领奖励与森林寻宝（任务中心：签到、浏览任务、阶梯累计大奖）
// ----------------------------------------------------

static NSMutableArray<NSDictionary *> *vitalityTaskQueue = nil;
static BOOL vitalityTaskRunning = NO;
static NSMutableSet<NSString *> *gDailyCompletedTasks = nil;
static NSMutableSet<NSString *> *gDailyFailedTasks = nil;
static NSMutableSet<NSString *> *gDailyLoggedClaimKeys = nil;
static NSString *gDailyTaskDate = nil;
static NSString *gCurrentExecutingTaskKey = nil;
static NSString *gCurrentExecutingTaskTitle = nil;
static NSString *gCurrentExecutingTaskAwardName = nil;
static BOOL gCurrentExecutingTaskIsMultiStage = NO;
static NSMutableDictionary<NSString *, NSNumber *> *gFarmTaskRetryCounts = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gVitalityTaskRetryCounts = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gLastTaskRightsTimes = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gDailyTaskExecCounts = nil;
static BOOL sSerialRoutineRunning = NO;
static NSTimeInterval sSerialRoutineStartedAt = 0;

static void initDailyTaskCache(void) {
    NSString *today = getCurrentDateString();
    if (!gDailyLoggedClaimKeys) {
        gDailyLoggedClaimKeys = [NSMutableSet set];
    }
    if (!gDailyTaskExecCounts) {
        gDailyTaskExecCounts = [NSMutableDictionary dictionary];
    }
    if (![gDailyTaskDate isEqualToString:today] || !gDailyCompletedTasks || !gDailyFailedTasks) {
        BOOL isCrossDay = (gDailyTaskDate.length > 0 && ![gDailyTaskDate isEqualToString:today]);
        gDailyTaskDate = today;
        [gDailyLoggedClaimKeys removeAllObjects];
        [gDailyTaskExecCounts removeAllObjects];
        if (!gFarmTaskRetryCounts) {
            gFarmTaskRetryCounts = [NSMutableDictionary dictionary];
        } else {
            [gFarmTaskRetryCounts removeAllObjects];
        }
        if (!gVitalityTaskRetryCounts) {
            gVitalityTaskRetryCounts = [NSMutableDictionary dictionary];
        } else {
            [gVitalityTaskRetryCounts removeAllObjects];
        }
        if (!gLastTaskRightsTimes) {
            gLastTaskRightsTimes = [NSMutableDictionary dictionary];
        } else {
            [gLastTaskRightsTimes removeAllObjects];
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *savedDate = [defaults stringForKey:@"vitality_task_cache_date"];
        if ([savedDate isEqualToString:today] && !isCrossDay) {
            NSArray *completed = [defaults objectForKey:@"vitality_daily_completed"];
            gDailyCompletedTasks = [NSMutableSet setWithArray:completed ?: @[]];
            NSArray *failed = [defaults objectForKey:@"vitality_daily_failed"];
            gDailyFailedTasks = [NSMutableSet setWithArray:failed ?: @[]];
            if (![defaults boolForKey:@"vitality_failed_reset_v331_leyuan3"]) {
                NSMutableSet *keepFailed = [NSMutableSet set];
                for (NSString *fk in gDailyFailedTasks) {
                    if (![fk containsString:@"LEYUAN"] && ![fk containsString:@"COMMON"] && ![fk containsString:@"GAME"]) {
                        [keepFailed addObject:fk];
                    }
                }
                gDailyFailedTasks = keepFailed;
                [defaults setObject:gDailyFailedTasks.allObjects forKey:@"vitality_daily_failed"];
                [defaults setBool:YES forKey:@"vitality_failed_reset_v331_leyuan3"];
                [defaults synchronize];
            }
        } else {
            gDailyCompletedTasks = [NSMutableSet set];
            gDailyFailedTasks = [NSMutableSet set];
            if (vitalityTaskQueue) {
                [vitalityTaskQueue removeAllObjects];
            }
            vitalityTaskRunning = NO;
            gCurrentExecutingTaskKey = nil;
            gCurrentExecutingTaskTitle = nil;
            gCurrentExecutingTaskAwardName = nil;
            gCurrentExecutingTaskIsMultiStage = NO;
            [defaults setObject:today forKey:@"vitality_task_cache_date"];
            [defaults setObject:@[] forKey:@"vitality_daily_completed"];
            [defaults setObject:@[] forKey:@"vitality_daily_failed"];
            [defaults synchronize];
            NSLog(@"[AntForestPort] 日期已跨天（%@），彻底清空任务完成缓存与待执行队列", today);
        }
        if (isCrossDay) {
            // 跨天彻底释放昨日残留的抽屉子桥接，确保零点后100%使用森林首页主桥接进行签到
            AntForestManager *afm = [AntForestManager sharedInstance];
            afm.rewardTaskBridge = nil;
        }
    }
}

static void saveDailyTaskCache(void) {
    if (!gDailyTaskDate.length) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:gDailyTaskDate forKey:@"vitality_task_cache_date"];
    [defaults setObject:[gDailyCompletedTasks allObjects] forKey:@"vitality_daily_completed"];
    [defaults setObject:[gDailyFailedTasks allObjects] forKey:@"vitality_daily_failed"];
    [defaults synchronize];
}

static BOOL isSafeRewardTask(NSString *taskType, NSString *title) {
    if (!taskType.length) return NO;
    if ([taskType isEqualToString:@"ZHRW_haoyibaomzx_202601"] ||
        [taskType isEqualToString:@"ZHRW_haoyibaoseyl_202512"] ||
        [taskType isEqualToString:@"FOREST_CONTINUOUS_COLLECT_ENERGY_7"] ||
        [taskType isEqualToString:@"ENERGYRAIN"] ||
        [taskType isEqualToString:@"ENERGY_XUANJIAO"] ||
        [taskType isEqualToString:@"ANTFOREST_DEFOLIATION"] ||
        [taskType isEqualToString:@"widget_0511"] ||
        [taskType isEqualToString:@"ONE_CLICK_WATERING_V1"] ||
        [taskType containsString:@"10THjiaoshui"] ||
        [taskType containsString:@"10ZN_JS"]) {
        return NO;
    }
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    
    // 明确不做领奖励中的“进入新版保护地”跳转任务，以及充值/局内“完成N个订单”游戏转化任务
    if ([lowerTitle containsString:@"新版保护地"] || [lowerTitle containsString:@"进入新版保护地"] ||
        [lowerTitle containsString:@"充值"] || [lowerType containsString:@"charge"] || [lowerType containsString:@"top_up"] ||
        ([lowerTitle containsString:@"完成"] && [lowerTitle containsString:@"订单"])) {
        return NO;
    }
    
    // 阶梯大奖类型安全可领
    if ([lowerType hasPrefix:@"acc_"] || [lowerType containsString:@"_acc_"] || [lowerType containsString:@"acc_"] || [lowerType containsString:@"stage_"] || [lowerType containsString:@"ladder"]) {
        return YES;
    }
    
    // AI摸鱼类任务安全可执行 (赠送每日摸鱼次数、看15s视频、去玩一玩森林小车车15s等)
    if ([lowerType containsString:@"aifish"] || [lowerType containsString:@"touch_fish"] || [lowerTitle containsString:@"摸鱼"]) {
        if ([lowerType containsString:@"kuaishou"] || [lowerTitle containsString:@"快手"] ||
            [lowerType containsString:@"zhuanhua"] || [lowerType containsString:@"cnxdy"] ||
            [lowerTitle containsString:@"击败"] || [lowerTitle containsString:@"打怪"] || [lowerTitle containsString:@"玩一玩超"]) {
            return NO;
        }
        return YES;
    }
    
    // 公益林任务为纯浏览（去看看），安全可执行
    if ([lowerType containsString:@"zhongshugongyilin"] || [lowerTitle containsString:@"公益林"]) {
        return YES;
    }
    // 支付宝会员中心任务为纯浏览，安全可执行
    if ([lowerType containsString:@"huiyuan"] || [lowerTitle containsString:@"会员中心"]) {
        return YES;
    }
    
    // 过滤真实付款与金融高危任务，注意避免误杀包含“支付宝”字样的安全浏览任务
    NSString *cleanTitle = [lowerTitle stringByReplacingOccurrencesOfString:@"支付宝" withString:@""];
    
    // 真实扣费、支付、借贷、开户、办卡、好友浇水等真实高危行为判定
    BOOL hasRealFinancialRisk = ([cleanTitle containsString:@"支付"] ||
                                 [cleanTitle containsString:@"付款"] ||
                                 [cleanTitle containsString:@"购买"] ||
                                 [cleanTitle containsString:@"下单"] ||
                                 [cleanTitle containsString:@"开户"] ||
                                 [cleanTitle containsString:@"办卡"] ||
                                 [cleanTitle containsString:@"借呗"] ||
                                 [cleanTitle containsString:@"花呗"] ||
                                 [cleanTitle containsString:@"信用卡"] ||
                                 [cleanTitle containsString:@"理财"] ||
                                 [cleanTitle containsString:@"基金"] ||
                                 [cleanTitle containsString:@"充值"] ||
                                 [cleanTitle containsString:@"缴费"] ||
                                 [cleanTitle containsString:@"出行"] ||
                                 [cleanTitle containsString:@"打车"] ||
                                 [cleanTitle containsString:@"外卖"] ||
                                 [cleanTitle containsString:@"自带杯"] ||
                                 [cleanTitle containsString:@"浇水"] ||
                                 [cleanTitle containsString:@"一键浇水"] ||
                                 [cleanTitle containsString:@"添加组件"] ||
                                 [cleanTitle containsString:@"给随机好友"]);
    
    // 搜索类与导流抽奖类任务（如“去淘宝签到领红包”、“搜‘宠物医保’养宠必备”、“搜‘好医保’得抽奖机会”、“搜‘今日热点’去看看”等），均为安全浏览/搜索导流，安全放行
    BOOL isPureSearchOrBrowseTask = ([lowerTitle containsString:@"搜"] ||
                                     [lowerTitle containsString:@"去看看"] ||
                                     [lowerTitle containsString:@"看一看"] ||
                                     [lowerTitle containsString:@"抽1次"] ||
                                     [lowerTitle containsString:@"逛"] ||
                                     [lowerTitle containsString:@"淘宝"] ||
                                     [lowerType containsString:@"search"] ||
                                     [lowerType containsString:@"taobao"] ||
                                     [lowerType hasPrefix:@"daoliu_"] ||
                                     [lowerType containsString:@"daoliu"]);
    if (isPureSearchOrBrowseTask && !hasRealFinancialRisk) {
        return YES;
    }
    
    // 严格过滤金融、保险、借贷、支付、荷包、好友随机浇水等高风险任务
    if ([lowerType containsString:@"haoyibao"] ||
        [lowerType containsString:@"insure"] ||
        [lowerType containsString:@"baoxian"] ||
        [lowerType containsString:@"jiebei"] ||
        [lowerType containsString:@"huabei"] ||
        [lowerType containsString:@"hebao"] ||
        [lowerType containsString:@"xiaohebao"] ||
        [lowerType containsString:@"jiaofei"] ||
        [lowerType containsString:@"chuxing"] ||
        [lowerType containsString:@"jiaoshui"] ||
        [lowerType containsString:@"continuous_collect"] ||
        [lowerType containsString:@"energy_xuanjiao"] ||
        [lowerType containsString:@"widget_"] ||
        [lowerType containsString:@"mhjlr"] ||
        [lowerType containsString:@"zhxf"] ||
        [lowerType containsString:@"_zhwufu"]) {
        return NO;
    }
    
    // 金融与高危扣费/支付/保险/荷包开户类任务严格拦截
    if ([cleanTitle containsString:@"保障"] ||
        [cleanTitle containsString:@"保险"] ||
        [cleanTitle containsString:@"好医保"] ||
        [cleanTitle containsString:@"荷包"] ||
        [cleanTitle containsString:@"多人荷包"] ||
        hasRealFinancialRisk) {
        return NO;
    }
    
    // 纯浏览/停留计时类任务（如“去淘宝签到领红包”、“玩一玩向僵尸开炮 浏览15s”、“玩一玩我的花园世界 浏览30s”、“去神奇鱼塘得能量 逛一逛可得”、“看视频得能量”），安全放行
    BOOL isDurationBrowseTask = ([cleanTitle containsString:@"浏览"] || [cleanTitle containsString:@"30s"] || [cleanTitle containsString:@"15s"] || [cleanTitle containsString:@"秒"] || [cleanTitle containsString:@"逛"] || [cleanTitle containsString:@"看看"] || [cleanTitle containsString:@"淘宝"] || [cleanTitle containsString:@"鱼塘"] || [cleanTitle containsString:@"向僵尸开炮"] || [cleanTitle containsString:@"花园世界"] || [cleanTitle containsString:@"视频"]);
    if (isDurationBrowseTask) {
        return YES;
    }
    
    // 拦截需在游戏内深度操作的非浏览类任务
    if (([cleanTitle containsString:@"玩游戏得"] && ![cleanTitle containsString:@"机会"] && ![lowerType containsString:@"daoliu"] && ![lowerType containsString:@"draw"]) ||
        [cleanTitle containsString:@"居民订单"] ||
        [cleanTitle containsString:@"升级建筑"] ||
        [cleanTitle containsString:@"闯关"] ||
        [cleanTitle containsString:@"通过1关"] ||
        [cleanTitle containsString:@"梦幻经理人"] ||
        [cleanTitle containsString:@"造化仙府"] ||
        [cleanTitle containsString:@"花园小镇"] ||
        [cleanTitle containsString:@"进入新版保护地"] ||
        [cleanTitle containsString:@"连续"] ||
        [cleanTitle containsString:@"垃圾"] ||
        [cleanTitle containsString:@"帮好友清理"]) {
        return NO;
    }
    return YES;
}

static BOOL isSafeOceanTask(NSString *taskType, NSString *title) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    
    // 明确不做神奇海洋“逛一逛惊喜市集”
    if ([lowerTitle containsString:@"惊喜市集"] || [lowerType containsString:@"jingxi"]) {
        return NO;
    }
    // 明确不做“进入新版保护地”与保护地跳转任务
    if ([lowerTitle containsString:@"进入新版保护地"]) {
        return NO;
    }
    // 明确不支持 finishTask RPC 的答题、捡垃圾、连续签到与外部小程序小游戏
    if ([lowerType containsString:@"dati"] || [lowerTitle containsString:@"答题"]) {
        return NO;
    }
    if ([lowerType containsString:@"rubbish"] || [lowerTitle containsString:@"垃圾"]) {
        return NO;
    }
    if ([lowerType containsString:@"visisit"] || [lowerType containsString:@"consecutive"] || [lowerTitle containsString:@"连续"] || [lowerTitle containsString:@"3天"]) {
        return NO;
    }
    // “玩一玩源星战域” 30s 浏览/随机任务安全放行；仅拦截局内击杀/订单/闯关/升级/招募类
    if ([lowerType containsString:@"yxzy"] || [lowerTitle containsString:@"源星战域"]) {
        if ([lowerTitle containsString:@"击杀"] || [lowerTitle containsString:@"订单"] || [lowerTitle containsString:@"闯关"] || [lowerTitle containsString:@"通过1关"] || [lowerTitle containsString:@"升级"] || [lowerTitle containsString:@"招募"]) {
            return NO;
        }
        return YES;
    }
    if ([lowerType containsString:@"hydrw"] || [lowerTitle containsString:@"玩一玩得拼图"] || [lowerTitle containsString:@"专区游戏"]) {
        return NO;
    }
    
    // 带有导流前缀 DAOLIU_ 的即便是游戏也是纯跳转/浏览安全任务（如 DAOLIU_SLJYG_DJW_GAME）
    if ([lowerType hasPrefix:@"daoliu_"] || [lowerType containsString:@"daoliu"]) {
        return YES;
    }
    
    // 纯游戏类若无导流前缀则不支持 RPC
    if ([lowerType containsString:@"game"] && ![lowerType containsString:@"daoliu"]) {
        return NO;
    }
    
    return isSafeRewardTask(taskType, title);
}

static BOOL isSafeAIFishTask(NSString *taskType, NSString *title) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    if ([lowerType containsString:@"kuaishou"] || [lowerTitle containsString:@"快手"] ||
        [lowerType containsString:@"xianyu"] || [lowerTitle containsString:@"闲鱼"] ||
        [lowerType containsString:@"jingxi"] || [lowerTitle containsString:@"惊喜市集"] ||
        [lowerTitle containsString:@"让闲置循环"] ||
        [lowerType containsString:@"zhuanhua"] || [lowerType containsString:@"cnxdy"] ||
        [lowerTitle containsString:@"击败"] || [lowerTitle containsString:@"打怪"] || [lowerTitle containsString:@"玩一玩超"] ||
        [lowerTitle containsString:@"安装"] || [lowerTitle containsString:@"下载"]) {
        return NO;
    }
    if ([lowerType containsString:@"aifish"] || [lowerType containsString:@"touch_fish"] || [lowerTitle containsString:@"摸鱼"]) {
        return YES;
    }
    return isSafeRewardTask(taskType, title);
}

static BOOL isSafeDodoTask(NSString *taskType, NSString *title, NSDictionary *baseInfo) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    // 跳过需要手动操作或外部/付费/社交交互的任务：添加桌面组件、送好友卡、帮好友抽卡、游戏内招募/付费任务
    if ([lowerType containsString:@"widget"] || [lowerTitle containsString:@"组件"] ||
        [lowerType isEqualToString:@"send_friend_card"] || [lowerTitle containsString:@"送好友卡片"] ||
        [lowerType isEqualToString:@"help_friend_collect"] || [lowerTitle containsString:@"帮好友抽卡"] ||
        [lowerType containsString:@"_ljrw_"] || [lowerTitle containsString:@"招募"] ||
        [lowerTitle containsString:@"付款"] || [lowerTitle containsString:@"支付"] ||
        [lowerTitle containsString:@"充值"] || [lowerTitle containsString:@"安装"] || [lowerTitle containsString:@"下载"]) {
        return NO;
    }
    NSString *playType = [baseInfo[@"taskProdPlayType"] isKindOfClass:NSString.class] ? baseInfo[@"taskProdPlayType"] : @"";
    if ([playType isEqualToString:@"VISIT_FLOAT_BALL"] ||
        [lowerType containsString:@"llrw"] ||
        [lowerType containsString:@"daoliu"] ||
        [lowerType containsString:@"lvserenwu"] ||
        [lowerTitle containsString:@"逛"] ||
        [lowerTitle containsString:@"去乐园看看"] ||
        [lowerTitle containsString:@"绿色回收"] ||
        [lowerTitle containsString:@"玩一玩"] ||
        [lowerTitle containsString:@"限时任务"]) {
        return YES;
    }
    return isSafeRewardTask(taskType, title);
}

static BOOL isSafeMonopolyTask(NSString *taskType, NSString *title) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    
    // 拦截安装/下载/快手外链及付费类高风险任务；“让闲置循环起来”与“去看科普视频”放行尝试（若服务端仍报 400000040，由 gDailyFailedTasks 当日自动熔断跳过）
    if ([lowerType containsString:@"kuaishou"] || [lowerTitle containsString:@"快手"] ||
        [lowerTitle containsString:@"安装"] || [lowerTitle containsString:@"下载"] ||
        [lowerTitle containsString:@"支付"] || [lowerTitle containsString:@"充值"] || [lowerTitle containsString:@"下单"]) {
        return NO;
    }
    
    // 带有导流前缀 DAOLIU_、科普视频、闲置循环逛一逛、接收保护地巡护攻略等均为保护地安全任务
    if ([lowerType hasPrefix:@"daoliu_"] || [lowerType containsString:@"daoliu"] ||
        [lowerTitle containsString:@"科普"] || [lowerTitle containsString:@"视频"] ||
        [lowerTitle containsString:@"让闲置循环"] || [lowerType containsString:@"xianyu"] ||
        [lowerTitle containsString:@"攻略"] || [lowerTitle containsString:@"接收"] ||
        [lowerType containsString:@"gonglue"] || [lowerType containsString:@"subscribe"]) {
        return YES;
    }
    
    return isSafeRewardTask(taskType, title);
}

static BOOL isSafeManorTask(NSString *taskType, NSString *title, NSDictionary *task) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    
    // 1. 真实付款、充值、捐款、闪购下单
    if ([lowerType containsString:@"pay"] ||
        [lowerType containsString:@"donate"] ||
        [lowerType containsString:@"czrwz"] ||
        [lowerType containsString:@"shangou"] ||
        [lowerTitle containsString:@"付款"] ||
        [lowerTitle containsString:@"支付"] ||
        [lowerTitle containsString:@"捐"] ||
        [lowerTitle containsString:@"充值"] ||
        [lowerTitle containsString:@"实付"]) {
        return NO;
    }
    
    // 2. 外部第三方独立 App（美团、今日头条、快手、饿了么、一淘、淘宝视频等）
    if ([lowerType containsString:@"meituan"] ||
        [lowerType containsString:@"toutiao"] ||
        [lowerType containsString:@"kuaishou"] ||
        [lowerType containsString:@"elm"] ||
        [lowerType containsString:@"eleme"] ||
        [lowerType containsString:@"yitao"] ||
        [lowerType containsString:@"taobao"] ||
        [lowerTitle containsString:@"美团"] ||
        [lowerTitle containsString:@"头条"] ||
        [lowerTitle containsString:@"快手"] ||
        [lowerTitle containsString:@"饿了么"] ||
        [lowerTitle containsString:@"一淘"] ||
        [lowerTitle containsString:@"淘宝视频"]) {
        return NO;
    }
    
    // 3. 系统组件/首页宫格/挨饿提醒
    if ([lowerType containsString:@"widget"] ||
        [lowerType containsString:@"push"] ||
        [lowerType containsString:@"gongge"] ||
        [lowerType containsString:@"add_app"] ||
        [lowerTitle containsString:@"小组件"] ||
        [lowerTitle containsString:@"提醒"] ||
        [lowerTitle containsString:@"首页"]) {
        return NO;
    }
    
    // 4. 外部游戏与关卡打怪
    if ([lowerType containsString:@"game"] ||
        [lowerType containsString:@"wfzy"] ||
        [lowerType containsString:@"wfyx"] ||
        [lowerType containsString:@"ljzc"] ||
        [lowerType containsString:@"sgbhsd"] ||
        [lowerType containsString:@"guandan"] ||
        [lowerType containsString:@"xjskp"] ||
        [lowerTitle containsString:@"小游戏"] ||
        [lowerTitle containsString:@"新游"] ||
        [lowerTitle containsString:@"玩一玩"] ||
        [lowerTitle containsString:@"击杀"] ||
        [lowerTitle containsString:@"招募"] ||
        [lowerTitle containsString:@"关卡"]) {
        return NO;
    }
    
    // 5. 消耗饲料或雇佣
    if ([lowerType containsString:@"fish"] ||
        [lowerType containsString:@"hire"] ||
        [lowerTitle containsString:@"喂鱼"] ||
        [lowerTitle containsString:@"雇佣"]) {
        return NO;
    }
    
    if (task && [task isKindOfClass:NSDictionary.class]) {
        NSString *playType = task[@"taskPlayType"] ?: @"";
        if ([playType isEqualToString:@"CALL_APP_OUT_TASK"]) return NO;
    }
    
    return YES;
}

static BOOL isSafeFarmTask(NSString *taskType, NSString *title) {
    if (!taskType.length) return NO;
    NSString *lowerType = taskType.lowercaseString;
    NSString *lowerTitle = title ? title.lowercaseString : @"";
    
    // 1. 鸡粪收取与纯施肥动作已在专属流程处理，严禁作为待办浏览任务入队
    if ([lowerType containsString:@"collect_manure"] || [lowerType containsString:@"spread_manure"] ||
        [lowerType isEqualToString:@"antfarm_collect_manure"]) {
        return NO;
    }
    
    // 2. 弹窗引导与迁移类伪任务（如 ORCHARD_POP_MIGRATE_XLIGHT 引导弹窗），严禁自动执行
    if ([lowerType containsString:@"pop"] || [lowerType containsString:@"migrate"] ||
        [lowerType containsString:@"dialog"] || [lowerTitle containsString:@"轻量"] ||
        [lowerTitle containsString:@"迁移"]) {
        return NO;
    }
    
    // 3. 严禁自动执行的非浏览/高风险/社交类/下单类/第三方评价类/小游戏关卡/外部App唤醒类任务
    // （服务端对此类任务明确不支持前端通用 RPC finishTask，必须由端内小游戏业务回调、userGrowth 外部 Scheme 唤醒或手动交互完成）
    if ([lowerType containsString:@"zhifu"] || [lowerType containsString:@"pay"] || [lowerTitle containsString:@"支付"] || [lowerTitle containsString:@"付款"] ||
        [lowerType containsString:@"insure"] || [lowerType containsString:@"baoxian"] || [lowerTitle containsString:@"保险"] ||
        [lowerType containsString:@"loan"] || [lowerTitle containsString:@"借呗"] || [lowerTitle containsString:@"花呗"] ||
        [lowerType containsString:@"order"] || [lowerType containsString:@"xiadan"] || [lowerTitle containsString:@"下单"] || [lowerTitle containsString:@"购买"] || [lowerTitle containsString:@"订单"] ||
        [lowerType containsString:@"zadan"] || [lowerTitle containsString:@"砸蛋"] ||
        [lowerType containsString:@"mhxcz"] ||
        [lowerType containsString:@"wzzt"] || [lowerTitle containsString:@"王者征途"] || [lowerTitle containsString:@"做30个任务"] || [lowerTitle containsString:@"做任务"] ||
        [lowerType containsString:@"gaode"] || [lowerTitle containsString:@"高德"] || [lowerTitle containsString:@"评价"] ||
        [lowerTitle containsString:@"分享"] || [lowerType containsString:@"sharer"] || [lowerType containsString:@"p2p"] ||
        [lowerTitle containsString:@"组队"] || [lowerTitle containsString:@"合种"] || [lowerTitle containsString:@"帮帮种"] || [lowerType containsString:@"team"] ||
        [lowerTitle containsString:@"下载"] || [lowerType containsString:@"caifu"] || [lowerType containsString:@"download"] ||
        [lowerTitle containsString:@"砍树"] || [lowerTitle containsString:@"关卡"] || [lowerTitle containsString:@"闯关"] || [lowerTitle containsString:@"闯5关"] || [lowerTitle containsString:@"通过"] || [lowerType containsString:@"zh_nlgj"] || [lowerType containsString:@"fkssj"] ||
        [lowerTitle containsString:@"倒水"] || [lowerTitle containsString:@"击杀"] ||
        [lowerType containsString:@"floatball_app"] ||
        [lowerType containsString:@"kuaishou"] || [lowerTitle containsString:@"快手"] ||
        [lowerType containsString:@"meituan"] || [lowerTitle containsString:@"美团"] ||
        [lowerType containsString:@"taobaochengjiu"] || [lowerTitle containsString:@"淘宝成就"] || [lowerTitle containsString:@"周边"] ||
        [lowerType containsString:@"jindouduobao"] || [lowerTitle containsString:@"夺宝"] || [lowerTitle containsString:@"新手引导"] ||
        [lowerTitle containsString:@"支金豆"] ||
        [lowerType containsString:@"_zh_"] || [lowerType containsString:@"charge"] || [lowerTitle containsString:@"充值"] ||
        [lowerType containsString:@"jiuyihuishou"] || [lowerTitle containsString:@"旧衣"] ||
        [lowerTitle containsString:@"签到领现金"] || [lowerTitle containsString:@"省钱会场"] ||
        [lowerType containsString:@"duanju"] || [lowerTitle containsString:@"短剧"] ||
        [lowerTitle containsString:@"刮刮乐"] || [lowerTitle containsString:@"逛助农好货"] || [lowerTitle containsString:@"逛好物最高得"] ||
        [lowerType containsString:@"group_1_step"]) {
        // 网商银行 / 网商贷看额度等官方安全浏览任务，予以放行（砍树、砸蛋等端内游戏内部动作严禁放行）
        if (!([lowerTitle containsString:@"网商"] || [lowerType containsString:@"wangshang"] || [lowerType containsString:@"wsyh"])) {
            return NO;
        }
    }
    
    // 4. 淘系商品导流任务（70000、104322等）在 antiep 网关无RPC配置，需在 Web 页面交互，禁止 RPC 直调
    if ([lowerType isEqualToString:@"70000"] || [lowerType isEqualToString:@"104322"]) {
        return NO;
    }
    
    // 5. 明确支持的白名单浏览与农场乐园小游戏特征（探针验证 100% 可通过 RPC 浏览时长完成并领奖）
    if (([lowerType containsString:@"floatball"] && ![lowerType containsString:@"floatball_app"]) ||
        [lowerType containsString:@"ncly"] ||
        [lowerType containsString:@"star30s"] ||
        [lowerType containsString:@"denghuo"] ||
        [lowerType containsString:@"chouchoule"] ||
        [lowerType containsString:@"jdly"] ||
        [lowerType containsString:@"qutoutiao"] ||
        [lowerType isEqualToString:@"58298"] || [lowerType containsString:@"defoliation"] ||
        [lowerType containsString:@"huiyuan"] ||
        [lowerType containsString:@"wsyh"] || [lowerType containsString:@"wangshang"] ||
        [lowerTitle containsString:@"网商"] || [lowerTitle containsString:@"会员"] ||
        [lowerTitle containsString:@"金豆乐园"] || [lowerTitle containsString:@"抽抽乐"] ||
        [lowerTitle containsString:@"精选商品"] ||
        [lowerTitle containsString:@"玩一玩"] ||
        [lowerTitle containsString:@"小游戏"] ||
        [lowerTitle containsString:@"寻道大千"] ||
        [lowerTitle containsString:@"保卫向日葵"] ||
        [lowerTitle containsString:@"烈焰觉醒"] ||
        [lowerTitle containsString:@"浪漫餐厅"] || [lowerType containsString:@"lmct"] ||
        [lowerTitle containsString:@"解螺丝"] ||
        [lowerTitle containsString:@"花园世界"] ||
        [lowerTitle containsString:@"消消消"] ||
        [lowerTitle containsString:@"助农"] || [lowerTitle containsString:@"好货"] || [lowerTitle containsString:@"好物"] ||
        [lowerTitle containsString:@"游戏"] ||
        [lowerTitle containsString:@"乐园"]) {
        return YES;
    }
    
    // 6. 其他常规安全浏览/搜一搜/体验/签到/触发任务（已通过上方 1~4 高危与端内交互黑名单过滤）
    if ([lowerTitle containsString:@"看精选"] || [lowerTitle containsString:@"浏览"] || [lowerTitle containsString:@"逛"] || [lowerTitle containsString:@"看"] ||
        [lowerTitle containsString:@"搜"] || [lowerTitle containsString:@"体验"] || [lowerTitle containsString:@"发现"] ||
        [lowerTitle containsString:@"打卡"] || [lowerTitle containsString:@"签到"] || [lowerTitle containsString:@"视频"] ||
        [lowerTitle containsString:@"福利"] || [lowerTitle containsString:@"频道"] || [lowerTitle containsString:@"领"] ||
        [lowerType containsString:@"xlight"] || [lowerType containsString:@"visit"] || [lowerType containsString:@"trigger"] ||
        [lowerType containsString:@"search"] || [lowerType containsString:@"browse"] || [lowerType containsString:@"daoliu"]) {
        return YES;
    }
    
    return NO;
}

- (NSString *)effectiveUrlForSceneCode:(NSString *)sceneCode {
    if ([sceneCode containsString:@"RESCUE"] || [sceneCode containsString:@"ANTOCEAN"] || [sceneCode containsString:@"OCEAN"]) {
        return self.oceanH5Url ?: @"https://2021003115672468.h5app.alipay.com/www/index.html?source=ANT_FOREST&showTaskPanel=yes";
    }
    if ([sceneCode containsString:@"AIFISH"] || [sceneCode containsString:@"ANTAIFISH"]) {
        return self.aiFishH5Url ?: @"https://render.alipay.com/p/yuyan/180020010001290531/index.html?caprMode=sync&source=ANT_OCEAN";
    }
    if ([sceneCode containsString:@"ANTDODO"] || [sceneCode containsString:@"DODO"]) {
        return self.dodoH5Url ?: @"https://render.alipay.com/p/yuyan/180020380000000108/index.html?caprMode=sync";
    }
    if ([sceneCode containsString:@"ANTFARM_FOOD"] || [sceneCode containsString:@"MANOR"]) {
        return self.manorH5Url ?: @"https://66666674.h5app.alipay.com/www/index.html";
    }
    if ([sceneCode containsString:@"FARM"] || [sceneCode containsString:@"ORCHARD"] || [sceneCode isEqualToString:@"10021"] || [sceneCode isEqualToString:@"3646"] || [sceneCode hasPrefix:@"BABA_"]) {
        return self.farmH5Url ?: @"https://render.alipay.com/p/yuyan/180020010001263018/game.html?caprMode=sync";
    }
    if ([sceneCode containsString:@"MONOPOLY"] || [sceneCode containsString:@"HSDWY"]) {
        return self.monopolyH5Url ?: @"https://render.alipay.com/p/yuyan/180020010001293606/index.html?caprMode=sync";
    }
    if ([sceneCode containsString:@"ACTIVITY_DRAW"]) {
        return self.lotteryH5Url ?: @"https://render.alipay.com/p/yuyan/180020010001279274/lotteryMachine.html?caprMode=sync&sceneCode=ANTFOREST_ACTIVITY_DRAW&source=task_entry&chInfo=task_entry";
    }
    if ([sceneCode containsString:@"DRAW"] || [sceneCode containsString:@"LOTTERY"] || [sceneCode containsString:@"VITALITY_EXCHANGE"]) {
        return self.lotteryH5Url ?: @"https://render.alipay.com/p/yuyan/180020010001279274/lotteryMachine.html?caprMode=sync&sceneCode=ANTFOREST_NORMAL_DRAW&source=task_entry&chInfo=task_entry";
    }
    return @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
}

- (NSString *)effectiveUrlForBridge:(PSDJsBridge *)bridge {
    if (bridge) {
        @try {
            id cv = [bridge respondsToSelector:@selector(contentView)] ? ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(contentView)) : nil;
            if ([cv respondsToSelector:@selector(url)]) {
                id u = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(url));
                if ([u isKindOfClass:NSURL.class] && [(NSURL *)u absoluteString].length) return [(NSURL *)u absoluteString];
                if ([u isKindOfClass:NSString.class] && [(NSString *)u length]) return (NSString *)u;
            }
            if ([cv respondsToSelector:@selector(URL)]) {
                id u = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(URL));
                if ([u isKindOfClass:NSURL.class] && [(NSURL *)u absoluteString].length) return [(NSURL *)u absoluteString];
            }
            if ([cv respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                if ([wv respondsToSelector:@selector(URL)]) {
                    NSURL *u = ((NSURL *(*)(id, SEL))objc_msgSend)(wv, @selector(URL));
                    if ([u isKindOfClass:NSURL.class] && u.absoluteString.length) return u.absoluteString;
                }
            }
            if ([bridge respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(webView));
                if ([wv respondsToSelector:@selector(URL)]) {
                    NSURL *u = ((NSURL *(*)(id, SEL))objc_msgSend)(wv, @selector(URL));
                    if ([u isKindOfClass:NSURL.class] && u.absoluteString.length) return u.absoluteString;
                }
            }
        } @catch (NSException *e) {}
    }
    return nil;
}

- (void)registerBridge:(id)bridge withUrl:(NSString *)url {
    if (!bridge) return;
    
    NSString *effectiveUrl = url.length ? url : [self effectiveUrlForBridge:bridge];
    NSString *lowerUrl = effectiveUrl.lowercaseString;
    
    if (lowerUrl.length) {
        if ([lowerUrl containsString:@"180020010001293606"] || [lowerUrl containsString:@"monopoly"] || [lowerUrl containsString:@"hsdwy"] || [lowerUrl containsString:@"patrol"] || [lowerUrl containsString:@"guardian"]) {
            self.monopolyBridge = bridge;
            self.monopolyH5Url = effectiveUrl;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self claimAllVisibleMonopolyRewardsOnWebView];
            });
        } else if ([lowerUrl containsString:@"180020010001290531"] || [lowerUrl containsString:@"aifish"] || [lowerUrl containsString:@"antaifish"]) {
            self.aiFishBridge = bridge;
            self.aiFishH5Url = effectiveUrl;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self claimAllVisibleAIFishRewardsOnWebView];
            });
        } else if ([lowerUrl containsString:@"180020010001263018"] || [lowerUrl containsString:@"farm"] || [lowerUrl containsString:@"orchard"]) {
            self.farmBridge = bridge;
            self.farmH5Url = effectiveUrl;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self claimAllVisibleFarmRewardsOnWebView];
            });
        } else if ([lowerUrl containsString:@"2021003115672468"] || [lowerUrl containsString:@"ocean"]) {
            self.oceanBridge = bridge;
            self.oceanH5Url = effectiveUrl;
        } else if ([lowerUrl containsString:@"180020010001279274"] || [lowerUrl containsString:@"lotterymachine"] || [lowerUrl containsString:@"draw"]) {
            self.lotteryBridge = bridge;
            self.lotteryH5Url = effectiveUrl;
        } else if ([lowerUrl containsString:@"pvphome"] || [lowerUrl containsString:@"pvp"] || [lowerUrl containsString:@"pkcontest"] || [lowerUrl containsString:@"pkfind"] || [lowerUrl containsString:@"challenge"] || [lowerUrl containsString:@"arena"] || [lowerUrl containsString:@"listrank"]) {
            self.lastPkInteractionTime = [[NSDate date] timeIntervalSince1970];
        } else if (([lowerUrl containsString:@"180020010001247580"] && [lowerUrl containsString:@"home.html"]) || [lowerUrl containsString:@"vitality"] || [lowerUrl containsString:@"reward"] || [lowerUrl hasSuffix:@"home.html"]) {
            self.jsBridge = bridge;
            self.rewardTaskBridge = bridge;
            self.rewardTaskH5Url = effectiveUrl;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self claimAllVisibleRewardTaskRewardsOnWebView];
            });
        } else {
            if (!self.jsBridge) {
                self.jsBridge = bridge;
            }
        }
    } else {
        if (!self.jsBridge) {
            self.jsBridge = bridge;
        }
    }
}

- (void)checkAndTriggerPageActionsForUrl:(NSString *)urlStr {
    if (!urlStr.length) return;
    NSString *lowerUrl = urlStr.lowercaseString;
    if ([lowerUrl containsString:@"pvphome"] || [lowerUrl containsString:@"pvp"] || [lowerUrl containsString:@"pkcontest"] || [lowerUrl containsString:@"pkfind"] || [lowerUrl containsString:@"challenge"] || [lowerUrl containsString:@"arena"] || [lowerUrl containsString:@"listrank"]) {
        self.lastPkInteractionTime = [[NSDate date] timeIntervalSince1970];
        return;
    }
    
    if ([lowerUrl containsString:@"180020010001293606"] || [lowerUrl containsString:@"monopoly"] || [lowerUrl containsString:@"hsdwy"] || [lowerUrl containsString:@"patrol"] || [lowerUrl containsString:@"guardian"]) {
        if (self.enableAutoPatrolNew) {
            [self queryMonopolyTaskListWithForce:YES];
            [self claimAllVisibleMonopolyRewardsOnWebView];
        }
    } else if ([lowerUrl containsString:@"180020010001290531"] || [lowerUrl containsString:@"aifish"] || [lowerUrl containsString:@"antaifish"]) {
        if (self.enableAutoAIFish) {
            [self queryAIFishTaskListWithForce:YES];
            [self claimAllVisibleAIFishRewardsOnWebView];
        }
    } else if ([lowerUrl containsString:@"180020010001263018"] || [lowerUrl containsString:@"farm"] || [lowerUrl containsString:@"orchard"]) {
        if (self.enableAutoFarmTasks) {
            [self queryFarmTaskListWithForce:YES];
            [self claimAllVisibleFarmRewardsOnWebView];
        }
    } else if ([lowerUrl containsString:@"2021003115672468"] || [lowerUrl containsString:@"ocean"]) {
        if (self.enableAutoOceanTasks) {
            [self queryOceanTaskListWithForce:YES];
        }
    } else if (([lowerUrl containsString:@"180020010001247580"] && [lowerUrl containsString:@"home.html"]) || [lowerUrl containsString:@"vitality"] || [lowerUrl containsString:@"reward"]) {
        if (self.enableAutoRewardTasks) {
            [self queryVitalityTaskListWithForce:YES];
            [self claimAllVisibleRewardTaskRewardsOnWebView];
        }
    }
}

- (NSString *)urlForSceneCode:(NSString *)scene bridge:(PSDJsBridge *)bridge {
    NSString *bridgeUrl = [self effectiveUrlForBridge:bridge];
    BOOL isBridgeOnLottery = bridgeUrl && ([bridgeUrl containsString:@"180020010001279274"] || [bridgeUrl.lowercaseString containsString:@"lotterymachine"]);
    if ([scene containsString:@"ACTIVITY_DRAW"]) {
        if (isBridgeOnLottery) {
            return bridgeUrl;
        }
        return self.lotteryH5Url ?: [self effectiveUrlForSceneCode:@"ANTFOREST_ACTIVITY_DRAW_TASK"];
    }
    if ([scene containsString:@"DRAW"] || [scene containsString:@"LOTTERY"]) {
        if (isBridgeOnLottery) {
            return bridgeUrl;
        }
        return self.lotteryH5Url ?: [self effectiveUrlForSceneCode:@"ANTFOREST_NORMAL_DRAW_TASK"];
    }
    if ([scene containsString:@"MONOPOLY"] || [scene containsString:@"HSDWY"]) {
        return self.monopolyH5Url ?: bridgeUrl ?: [self effectiveUrlForSceneCode:@"ANTFOREST_MONOPOLY_TASK_HSDWY"];
    }
    return bridgeUrl ?: [self effectiveUrlForSceneCode:scene];
}

-(void)probeAndRestoreBridges {
    static BOOL sIsProbingBridges = NO;
    if (sIsProbingBridges) return;
    sIsProbingBridges = YES;
    @try {
        if (self.bridgeProbeHandler) {
            self.bridgeProbeHandler();
        }
        if (!self.rewardTaskBridge && self.jsBridge) {
            self.rewardTaskBridge = self.jsBridge;
        }
    } @finally {
        sIsProbingBridges = NO;
    }
}

-(void)queryVitalityTaskList {
    [self queryVitalityTaskListWithForce:NO];
}

-(void)queryVitalityTaskListWithForce:(BOOL)force {
    BOOL isWithinActive = isWithinTaskActiveHours();
    BOOL isSignedToday = NO;
    initDailyTaskCache();
    @synchronized(self) {
        isSignedToday = [gDailyCompletedTasks containsObject:@"SIGN_TODAY"];
    }
    
    // 零点后支持自动签到；若今日签到已完成且处于凌晨时段（00:00~07:00），常规做任务静默挂起等待早7点执行
    if (!isWithinActive && isSignedToday) {
        static NSTimeInterval sLastSilentLogTime = 0;
        NSTimeInterval nowTime = [[NSDate date] timeIntervalSince1970];
        if (nowTime - sLastSilentLogTime > 1800.0) {
            sLastSilentLogTime = nowTime;
            [self recordStage:[NSString stringWithFormat:@"领奖励：今日签到已完成，常规做任务处于静默期，%@ 后自动唤醒执行", getTaskActiveStartTimeString()]];
        }
        return;
    }
    
    static NSTimeInterval lastQueryVitalityTaskListTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryVitalityTaskListTime < 2.0)) return;
    lastQueryVitalityTaskListTime = now;
    
    [self probeAndRestoreBridges];
    if (!self.rewardTaskBridge && self.jsBridge) {
        self.rewardTaskBridge = self.jsBridge;
    }
    PSDJsBridge *bridge = self.rewardTaskBridge;
    if (!bridge) {
        bridge = self.jsBridge ?: self.oceanBridge ?: self.aiFishBridge ?: self.farmBridge ?: self.monopolyBridge ?: self.lotteryBridge;
    }
    if (!self.enableAutoRewardTasks || !bridge) {
        if (self.enableAutoRewardTasks) [self recordStage:@"诊断 · 首页后台：等待领奖励任务桥接"];
        return;
    }
    initDailyTaskCache();
    // 严禁在此处清空 gVitalityTaskRetryCounts！force=YES 会在每批任务完成 2.5 秒后自动刷新调用，
    // 若在此处清空会导致失败任务在 2.5 秒后重试计数归零，形成无限死循环重试。
    // gVitalityTaskRetryCounts 仅在每轮 15 分钟定时全量扫描（autoCollectBubbles）启动时重置。
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum2 = [AntForestManager getNumberRandom:15];
    
    // 严格使用森林原生 URL 派发任务 RPC，彻底杜绝跨 AppId 污染或被子页面误拦截
    NSString *fixedForestHomeUrl = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    PSDJsBridge *forestHomeBridge = self.jsBridge ?: bridge;
    NSString *urlForestHome = fixedForestHomeUrl;
    NSString *homeDynamic = [self effectiveUrlForBridge:forestHomeBridge];
    NSString *homeDynamicLower = homeDynamic.lowercaseString;
    if (homeDynamic.length && [homeDynamicLower containsString:@"home.html"] && ![homeDynamicLower containsString:@"pvphome"] && ![homeDynamicLower containsString:@"pk"] && ![homeDynamicLower containsString:@"challenge"] && ![homeDynamic containsString:@"180020010001293606"]) {
        urlForestHome = homeDynamic;
    }
    
    NSString *urlDynamic = [self effectiveUrlForBridge:bridge];
    NSString *urlDynamicLower = urlDynamic.lowercaseString;
    NSString *urlVitality = fixedForestHomeUrl;
    if (urlDynamic.length && [urlDynamicLower containsString:@"home.html"] && ![urlDynamicLower containsString:@"pvphome"] && ![urlDynamicLower containsString:@"pk"] && ![urlDynamicLower containsString:@"challenge"] && ![urlDynamic containsString:@"180020010001293606"]) {
        urlVitality = urlDynamic;
    }
    
    if (isWithinActive) {
        NSLog(@"[AntForestPort] 任务中心：正在拉取最新任务列表与阶段奖励...");
    } else {
        NSLog(@"[AntForestPort] 任务中心：正在拉取今日能量签到 (零点后自动签到，常规任务将在早7点开启)...");
    }
    
    // 1. 主线日常任务列表与每日能量签到 (主通道必须派发至森林首页 Bridge: forestHomeBridge，确保零点跨天100%成功拉取)
    // 1.1 主线日常任务列表与每日能量签到（必须携带 fromAct: home_task_list 与版本 20250821，服务端方会下发完整 forestSignVOList 与 signId）
    NSString *forestArg1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryTaskList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"20250821\",\"fromAct\":\"home_task_list\",\"source\":\"ANTFOREST\"}],\"appName\":\"antforest\",\"getResponse\":true},\"callbackId\":\"rpc_%@.%@_htl\"}]", timeStamp, randNum2];
    [self safeFlushBridge:forestHomeBridge message:forestArg1 url:urlForestHome];
    if (bridge && bridge != forestHomeBridge) {
        [self safeFlushBridge:bridge message:forestArg1 url:urlVitality];
    }
    
    // 1.2 签到专区任务列表（fromAct: home_sign_task_list，双通道确保签到实体百分之百下发）
    NSString *forestArgSign = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryTaskList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"20250821\",\"fromAct\":\"home_sign_task_list\",\"source\":\"ANTFOREST\"}],\"appName\":\"antforest\",\"getResponse\":true},\"callbackId\":\"rpc_%@.%@_hst\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:forestHomeBridge message:forestArgSign url:urlForestHome];
    if (bridge && bridge != forestHomeBridge) {
        [self safeFlushBridge:bridge message:forestArgSign url:urlVitality];
    }
    
    // 1.3 官方通用签到信息查询 (queryCommonSign，返回 forestSignVO)
    NSString *forestArgCommonSign = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryCommonSign\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizType\":\"ANTFOREST_ENERGY_TASK_SIGN\",\"withEntity\":true}],\"appName\":\"antforest\",\"getResponse\":true},\"callbackId\":\"rpc_%@.%@_cs\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:forestHomeBridge message:forestArgCommonSign url:urlForestHome];
    if (bridge && bridge != forestHomeBridge) {
        [self safeFlushBridge:bridge message:forestArgCommonSign url:urlVitality];
    }
    
    // 1.4 若今日尚未完成签到，主动发送一次默认签到 RPC（双发保障：即使 queryTaskList 回包慢，也能直接签到成功）
    if (!isSignedToday) {
        [self signVitalityTask:@"" sceneCode:@"ANTFOREST_ENERGY_TASK_SIGN"];
    }
    
    // 2. 现代任务中心领奖励任务 (ANTFOREST_VITALITY_TASK，携带真实抽屉 extend 与 source，确保首页即可返回并自动领取 +40g/+60g/+100g 阶梯累计奖励)
    if (isWithinActive) {
        NSString *argVitality1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"extend\":{\"businessSource\":\"ANTFOREST-home_task_list\",\"osType\":\"ios\",\"version\":\"20260109\"},\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST_VITALITY_TASK\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argVitality1 url:urlVitality];
        if (forestHomeBridge && forestHomeBridge != bridge) {
            [self safeFlushBridge:forestHomeBridge message:argVitality1 url:urlForestHome];
        }
    }
}

-(void)queryLotteryTaskList {
    [self queryLotteryTaskListWithForce:NO];
}

static NSString *sNormalDrawActivityId = nil;
static NSString *sActivityDrawActivityId = nil;

-(void)queryLotteryTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoRewardTasks) return;
    PSDJsBridge *bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) {
        [self recordStage:@"森林寻宝：等待寻宝界面桥接就绪..."];
        return;
    }
    initDailyTaskCache();
    
    static NSTimeInterval lastQueryLotteryTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryLotteryTime < 2.0)) return;
    lastQueryLotteryTime = now;
    
    sLastQueriedSceneCode = @"ANTFOREST_NORMAL_DRAW_TASK";
    [self notifyActiveH5PageToRefresh];
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *urlDraw1 = self.lotteryH5Url ?: [self urlForSceneCode:@"ANTFOREST_NORMAL_DRAW_TASK" bridge:bridge];
    NSString *urlDraw2 = self.lotteryH5Url ?: [self urlForSceneCode:@"ANTFOREST_ACTIVITY_DRAW_TASK" bridge:bridge];
    
    NSLog(@"[AntForestPort] 森林寻宝：已进入寻宝界面，正在拉取寻宝日常与活动任务列表...");
    
    if (!sNormalDrawActivityId.length) {
        NSString *argEnter1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiepdrawprod.enterDrawActivityopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"activityId\":\"\",\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST_NORMAL_DRAW\",\"source\":\"task_entry\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argEnter1 url:urlDraw1];
    }
    if (!sActivityDrawActivityId.length) {
        NSString *argEnter2 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiepdrawprod.enterDrawActivityopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"activityId\":\"\",\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST_ACTIVITY_DRAW\",\"source\":\"task_entry\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argEnter2 url:urlDraw2];
    }
    
    NSString *argDraw1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFOREST_NORMAL_DRAW_TASK\",\"source\":\"ANTFOREST\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [bridge _doFlushMessageQueue:argDraw1 url:urlDraw1];

    NSString *argDraw2 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFOREST_ACTIVITY_DRAW_TASK\",\"source\":\"ANTFOREST\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [bridge _doFlushMessageQueue:argDraw2 url:urlDraw2];
}

-(void)queryMonopolyTaskList {
    [self queryMonopolyTaskListWithForce:NO];
}

-(void)queryMonopolyTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoPatrolNew) return;
    PSDJsBridge *bridge = self.monopolyBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    
    static NSTimeInterval lastQueryMonopolyTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryMonopolyTime < 2.0)) return;
    lastQueryMonopolyTime = now;
    
    sLastQueriedSceneCode = @"ANTFOREST_MONOPOLY_TASK_HSDWY";
    [self notifyActiveH5PageToRefresh];
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *monopolyScene = @"ANTFOREST_MONOPOLY_TASK_HSDWY";
    NSString *urlMonopoly = self.monopolyH5Url ?: [self effectiveUrlForBridge:bridge] ?: [self effectiveUrlForSceneCode:monopolyScene];
    NSString *savedRegion = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastMonopolyRegionCode"];
    NSMutableArray<NSString *> *regions = [NSMutableArray array];
    if (savedRegion.length) [regions addObject:savedRegion];
    if (![regions containsObject:@"yushudongzhongbaohudi"]) [regions addObject:@"yushudongzhongbaohudi"];
    if (![regions containsObject:@"hongshandongwuyuan"]) [regions addObject:@"hongshandongwuyuan"];
    NSLog(@"[AntForestPort] 新版保护地：读取保护地巡护任务列表 (%@)", [regions componentsJoinedByString:@","]);
    double regDelay = 0.0;
    for (NSString *regCode in regions) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(regDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PSDJsBridge *b = self.monopolyBridge ?: self.jsBridge;
            if (!b) return;
            NSString *tsReg = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *argMono = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"extend\":{\"regionCode\":\"%@\"},\"sceneCode\":\"%@\",\"source\":\"ANTFOREST\",\"requestType\":\"RPC\",\"zoneId\":\"Asia/Shanghai\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", regCode, monopolyScene, [AntForestManager getNumberRandom:16], tsReg, [AntForestManager getNumberRandom:15]];
            [self safeFlushBridge:b message:argMono url:urlMonopoly];
        });
        regDelay += 0.5;
    }
    
    // 同步触发新版保护地首页领机会与自动掷骰子状态查询（支持森林首页后台直接跑，每 5 分钟至多触发一次）
    static NSTimeInterval sLastMonopolyDiceQuery = 0;
    if (force || (now - sLastMonopolyDiceQuery >= 300.0)) {
        sLastMonopolyDiceQuery = now;
        NSString *uid1 = [AntForestManager getNumberRandom:16];
        NSString *argProps = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.triggerHomePageProps\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"monopoly_home_animal\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uid1, timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argProps url:urlMonopoly];
        
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *uid2 = [AntForestManager getNumberRandom:16];
            NSString *argEntry = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.queryMonopolyEntryInfo\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"monopoly_home_animal\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uid2, ts2, [AntForestManager getNumberRandom:15]];
            [self safeFlushBridge:bridge message:argEntry url:urlMonopoly];
        });
    }
}

static NSString *sOceanQuizCompletedDate = nil;

-(void)queryOceanTaskList {
    [self queryOceanTaskListWithForce:NO];
}

-(void)queryOceanTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoOceanTasks) return;
    PSDJsBridge *bridge = self.oceanBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    
    static NSTimeInterval lastQueryOceanTaskListTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryOceanTaskListTime < 2.0)) return;
    lastQueryOceanTaskListTime = now;
    
    // 主动让 WebView 触发 pullRefresh 事件，刷新前端页面与抽屉组件
    [self notifyActiveH5PageToRefresh];
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *urlOcean = self.oceanH5Url ?: [self effectiveUrlForBridge:bridge] ?: [self effectiveUrlForSceneCode:@"ANTOCEAN_TASK"];
    
    // 1. ANTOCEAN_TASK (神奇海洋主任务与拼图，权威接口 alipay.antocean.ocean.h5.queryTaskList)
    NSString *randTask = [AntForestManager getNumberRandom:15];
    NSString *uniqueIdTask = [NSString stringWithFormat:@"%@%@", timeStamp, randTask];
    NSString *argOceanTask = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryTaskList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"extend\":{},\"fromAct\":\"dynamic_task\",\"sceneCode\":\"ANTOCEAN_TASK\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uniqueIdTask, timeStamp, randTask];
    NSLog(@"[AntForestPort] 神奇海洋：正在拉取主任务与拼图列表 (queryTaskList)...");
    [bridge _doFlushMessageQueue:argOceanTask url:urlOcean];
    
    // 2. ANTOCEAN_AVATAR_TASK (潘多拉海域副本任务)
    NSString *randAvatar = [AntForestManager getNumberRandom:15];
    NSString *uniqueIdAvatar = [NSString stringWithFormat:@"%@%@", timeStamp, randAvatar];
    NSString *argOceanAvatar = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryTaskList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"fromAct\":\"dynamic_task\",\"sceneCode\":\"ANTOCEAN_AVATAR_TASK\",\"source\":\"seaAreaList\",\"uniqueId\":\"%@\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uniqueIdAvatar, timeStamp, randAvatar];
    [bridge _doFlushMessageQueue:argOceanAvatar url:urlOcean];
    
    // 3. 神奇海洋主页状态 (queryHomePage)
    NSString *randHome = [AntForestManager getNumberRandom:15];
    NSString *uniqueIdHome = [NSString stringWithFormat:@"%@%@", timeStamp, randHome];
    NSString *argOceanHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryHomePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uniqueIdHome, timeStamp, randHome];
    [bridge _doFlushMessageQueue:argOceanHome url:urlOcean];
    
    // 4. ANTAIFISH_RESCUE_AND_RESTORE (海洋救助动物任务，如逛一逛惊喜市集等，补充 OpenGreen 任务网关)
    NSString *argOceanRescue = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTAIFISH_RESCUE_AND_RESTORE\",\"source\":\"ANT_OCEAN\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [bridge _doFlushMessageQueue:argOceanRescue url:urlOcean];
    
    // 5. 神奇海洋每日自动答题（错峰 1.2s 触发，避免与前 4 个同毫秒 RPC 并发拥堵）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self triggerOceanDailyQuizWithForce:force];
    });
    
    // 6. 神奇海洋自动迎回伙伴 & 限时挑战（神秘海域）检测（对齐 Sesame-GR queryMiscInfo -> querySeaAreaDetailList -> combineFish / createSeaAreaExtraCollect）
    static NSTimeInterval sLastOceanMiscQueryTime = 0;
    if (now - sLastOceanMiscQueryTime >= 60.0) {
        sLastOceanMiscQueryTime = now;
        NSString *rnMisc = [AntForestManager getNumberRandom:15];
        NSString *argMisc = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.queryMiscInfo\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"queryBizTypes\":[\"HOME_TIPS_REFRESH\"],\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_misc_%@.%@\"}]", timeStamp, rnMisc, timeStamp, rnMisc];
        [self safeFlushBridge:bridge message:argMisc url:urlOcean];
    }
}

static BOOL sOceanQuizGetPending = NO;
static NSTimeInterval sOceanQuizGetPendingAt = 0;
static BOOL sOceanQuizSubmitPending = NO;
static NSTimeInterval sOceanQuizSubmitPendingAt = 0;
static NSTimeInterval sLastOceanSeaAreaDetailTime = 0;

-(void)triggerOceanDailyQuizWithForce:(BOOL)force {
    if (!self.enableAutoOceanTasks || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.oceanBridge ?: self.jsBridge;
    if (!bridge) return;
    static NSTimeInterval sLastOceanQuizQueryTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *todayOcean = getCurrentDateString();
    if (!force && [sOceanQuizCompletedDate isEqualToString:todayOcean]) return;
    if (!force && (now - sLastOceanQuizQueryTime < 45.0)) return;
    if (force && (now - sLastOceanQuizQueryTime < 8.0)) return;
    sLastOceanQuizQueryTime = now;
    if (sOceanQuizSubmitPending && (now - sOceanQuizSubmitPendingAt > 20.0)) {
        sOceanQuizSubmitPending = NO;
    }
    sOceanQuizGetPending = YES;
    sOceanQuizGetPendingAt = now;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlOcean = self.oceanH5Url ?: [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argQuizGet = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.reading.game.dada.openDailyAnswer.getQuestion\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"activityId\":\"363\",\"dadaVersion\":\"1.3.0\",\"version\":1}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_quiz_get_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argQuizGet url:urlOcean];
}

-(void)triggerOceanSeaAreaDetailQuery {
    PSDJsBridge *bridge = self.oceanBridge ?: self.jsBridge;
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    sLastOceanSeaAreaDetailTime = now;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *rn = [AntForestManager getNumberRandom:15];
    NSString *urlOcean = self.oceanH5Url ?: [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argDetail = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.querySeaAreaDetailList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"seaAreaCode\":\"\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"targetUserId\":\"\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_seaarea_%@.%@\"}]", ts, rn, ts, rn];
    [self safeFlushBridge:bridge message:argDetail url:urlOcean];
}

-(void)triggerOceanCombineFish:(NSString *)fishId {
    if (!fishId.length) return;
    PSDJsBridge *bridge = self.oceanBridge ?: self.jsBridge;
    if (!bridge) return;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *rn = [AntForestManager getNumberRandom:15];
    NSString *urlOcean = self.oceanH5Url ?: [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argCombine = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.combineFish\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"fishId\":\"%@\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_combine_%@.%@\"}]", fishId, ts, rn, ts, rn];
    [self safeFlushBridge:bridge message:argCombine url:urlOcean];
}

-(void)handleOceanQuizAndCombineResponse:(id)args respId:(NSString *)respId {
    if (![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *data = [args[@"resData"] isKindOfClass:NSDictionary.class] ? args[@"resData"] : args;
    if (![data isKindOfClass:NSDictionary.class]) return;
    PSDJsBridge *bridge = self.oceanBridge ?: self.jsBridge;
    if (!bridge) return;
    NSString *urlOcean = self.oceanH5Url ?: [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *today = getCurrentDateString();
    
    // A. 神奇海洋自动答题 getQuestion 回包（按载荷字段匹配，兼容 NSNumber/NSString questionId）
    if ([respId containsString:@"rpc_ocean_quiz_get_"] || (data[@"questionId"] != nil && [data[@"options"] isKindOfClass:NSArray.class]) || (sOceanQuizGetPending && data[@"answered"] != nil)) {
        sOceanQuizGetPending = NO;
        id rawQid = data[@"questionId"];
        NSString *questionId = (rawQid && rawQid != (id)[NSNull null]) ? [NSString stringWithFormat:@"%@", rawQid] : @"";
        if ([data[@"answered"] boolValue]) {
            sOceanQuizCompletedDate = today;
            return;
        }
        NSArray *options = [data[@"options"] isKindOfClass:NSArray.class] ? data[@"options"] : nil;
        id rawFirstOpt = options.count ? options.firstObject : nil;
        NSString *answer = (rawFirstOpt && rawFirstOpt != (id)[NSNull null]) ? [NSString stringWithFormat:@"%@", rawFirstOpt] : @"";
        if (sOceanQuizSubmitPending && ([[NSDate date] timeIntervalSince1970] - sOceanQuizSubmitPendingAt > 20.0)) {
            sOceanQuizSubmitPending = NO;
        }
        if (questionId.length && answer.length && !sOceanQuizSubmitPending) {
            sOceanQuizSubmitPending = YES;
            sOceanQuizSubmitPendingAt = [[NSDate date] timeIntervalSince1970];
            [self recordStage:@"神奇海洋：检测到今日海洋知识问答未完成，正在后台自动答题..."];
            // 对齐 Sesame-GR：先上报一次 dada.mdap.record(visit) 再提交答案
            NSString *tsRec = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *argRec = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.reading.game.dada.mdap.record\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"behavior\":\"visit\",\"dadaVersion\":\"1.3.0\",\"version\":\"1\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_quiz_rec_%@.%@\"}]", tsRec, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:bridge message:argRec url:urlOcean];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSDictionary *reqObj = @{
                    @"activityId": @"363",
                    @"answer": answer,
                    @"dadaVersion": @"1.3.0",
                    @"outBizId": @"ANTOCEAN_DATI_PINTU_722_new",
                    @"questionId": questionId,
                    @"version": @"1"
                };
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSDictionary *payload = @{
                    @"handlerName": @"rpc",
                    @"data": @{
                        @"operationType": @"com.alipay.reading.game.dada.openDailyAnswer.submitAnswer",
                        @"showError": @NO,
                        @"showLoading": @NO,
                        @"requestData": @[reqObj],
                        @"getResponse": @YES
                    },
                    @"callbackId": [NSString stringWithFormat:@"rpc_ocean_quiz_submit_%@.%@", ts, [AntForestManager getNumberRandom:12]]
                };
                NSData *jd = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
                if (jd) {
                    NSString *argSubmit = [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding];
                    [self safeFlushBridge:bridge message:argSubmit url:urlOcean];
                }
            });
        }
        return;
    }
    
    // B. 神奇海洋自动答题 submitAnswer 回包
    if ([respId containsString:@"rpc_ocean_quiz_submit_"] || (sOceanQuizSubmitPending && (data[@"correct"] != nil || data[@"rightAnswer"] != nil || data[@"answer"] != nil))) {
        sOceanQuizSubmitPending = NO;
        sOceanQuizCompletedDate = today;
        BOOL ok = [data[@"success"] boolValue] || [[NSString stringWithFormat:@"%@", data[@"resultCode"] ?: @""] isEqualToString:@"SUCCESS"] || data[@"correct"] != nil;
        if (ok) {
            [self recordStage:@"神奇海洋：每日海洋知识答题已完成，即将刷新领取拼图奖励"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self queryOceanTaskListWithForce:YES];
            });
        }
        return;
    }
    
    // C. queryMiscInfo 回包：检测到 fishCanBeCombined / canBeRepaired 或距上次海域详情检查超过 10 分钟时，拉取海域详情（同时检测是否可开启限时挑战/神秘海域）
    if ([respId containsString:@"rpc_ocean_misc_"] || [data[@"miscHandlerVOMap"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *miscMap = [data[@"miscHandlerVOMap"] isKindOfClass:NSDictionary.class] ? data[@"miscHandlerVOMap"] : nil;
        NSDictionary *tips = [miscMap[@"HOME_TIPS_REFRESH"] isKindOfClass:NSDictionary.class] ? miscMap[@"HOME_TIPS_REFRESH"] : nil;
        NSTimeInterval nowMisc = [[NSDate date] timeIntervalSince1970];
        if ([tips[@"fishCanBeCombined"] boolValue] || [tips[@"canBeRepaired"] boolValue] || (nowMisc - sLastOceanSeaAreaDetailTime >= 600.0)) {
            [self triggerOceanSeaAreaDetailQuery];
        }
        return;
    }
    
    // D. querySeaAreaDetailList 回包：1) 自动开启限时挑战（神秘海域）；2) 遍历可迎回伙伴 combineFish；3) 自动修复待解锁新海域
    if ([respId containsString:@"rpc_ocean_seaarea_"] || [data[@"seaAreaVOs"] isKindOfClass:NSArray.class]) {
        if ([data[@"awardSeaAreaCanCreateExtraCollect"] boolValue]) {
            static NSTimeInterval sLastCreateExtraTime = 0;
            NSTimeInterval nowExtra = [[NSDate date] timeIntervalSince1970];
            if (nowExtra - sLastCreateExtraTime >= 30.0) {
                sLastCreateExtraTime = nowExtra;
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)(nowExtra * 1000)];
                NSString *rn = [AntForestManager getNumberRandom:15];
                NSString *argExtra = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.createSeaAreaExtraCollect\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"chInfo_ch_appcollect__chsub_my-recentlyUsed\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_extra_%@.%@\"}]", ts, rn, ts, rn];
                [self recordStage:@"神奇海洋：海域鱼群拼图已全部迎回，正在自动开启限时挑战（神秘海域）..."];
                [self safeFlushBridge:bridge message:argExtra url:urlOcean];
            }
        }
        NSArray *seaAreaVOs = [data[@"seaAreaVOs"] isKindOfClass:NSArray.class] ? data[@"seaAreaVOs"] : nil;
        NSMutableArray<NSString *> *fishIdsToCombine = [NSMutableArray array];
        for (id areaObj in seaAreaVOs) {
            if (![areaObj isKindOfClass:NSDictionary.class]) continue;
            NSArray *fishVOs = [areaObj[@"fishVO"] isKindOfClass:NSArray.class] ? areaObj[@"fishVO"] : nil;
            for (id fObj in fishVOs) {
                if (![fObj isKindOfClass:NSDictionary.class]) continue;
                if (![fObj[@"unlock"] boolValue] && [fObj[@"status"] isEqualToString:@"COMPLETED"]) {
                    NSString *fid = [NSString stringWithFormat:@"%@", fObj[@"id"] ?: @""];
                    if (fid.length && ![fishIdsToCombine containsObject:fid]) [fishIdsToCombine addObject:fid];
                }
            }
            NSDictionary *extraVO = [areaObj[@"seaAreaExtraCollectVO"] isKindOfClass:NSDictionary.class] ? areaObj[@"seaAreaExtraCollectVO"] : nil;
            if (extraVO && ![extraVO[@"status"] isEqualToString:@"FINISHED"]) {
                NSArray *extraFish = [extraVO[@"fishVO"] isKindOfClass:NSArray.class] ? extraVO[@"fishVO"] : nil;
                for (id fObj in extraFish) {
                    if (![fObj isKindOfClass:NSDictionary.class]) continue;
                    if (![fObj[@"unlock"] boolValue] && [fObj[@"status"] isEqualToString:@"COMPLETED"]) {
                        NSString *fid = [NSString stringWithFormat:@"%@", fObj[@"id"] ?: @""];
                        if (fid.length && ![fishIdsToCombine containsObject:fid]) [fishIdsToCombine addObject:fid];
                    }
                }
            }
        }
        NSDictionary *lastArea = [seaAreaVOs.lastObject isKindOfClass:NSDictionary.class] ? seaAreaVOs.lastObject : nil;
        if (lastArea && [[NSString stringWithFormat:@"%@", lastArea[@"status"] ?: @""] isEqualToString:@"WAIT_FOR_UNLOCK"]) {
            static NSTimeInterval sLastRepairAreaTime = 0;
            NSTimeInterval nowRep = [[NSDate date] timeIntervalSince1970];
            if (nowRep - sLastRepairAreaTime >= 60.0) {
                sLastRepairAreaTime = nowRep;
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)(nowRep * 1000)];
                NSString *rn = [AntForestManager getNumberRandom:15];
                NSString *argRepair = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.repairSeaArea\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_repair_%@.%@\"}]", ts, rn, ts, rn];
                [self recordStage:@"神奇海洋：检测到新海域待解锁，正在自动开启新海域..."];
                [self safeFlushBridge:bridge message:argRepair url:urlOcean];
            }
        }
        double delay = 0.2;
        for (NSString *fid in fishIdsToCombine) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self triggerOceanCombineFish:fid];
            });
            delay += 1.0;
        }
        return;
    }
    
    // E. combineFish 迎回成功回包：迎回后延迟 1.5s 复查海域详情，确保最后一条鱼迎回后立即触发开启限时挑战
    if ([respId containsString:@"rpc_ocean_combine_"] || [data[@"fishDetailVO"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *fishDetail = [data[@"fishDetailVO"] isKindOfClass:NSDictionary.class] ? data[@"fishDetailVO"] : nil;
        NSString *fishName = [fishDetail[@"name"] isKindOfClass:NSString.class] ? fishDetail[@"name"] : @"海洋伙伴";
        if (fishDetail || [data[@"success"] boolValue]) {
            [self recordStage:[NSString stringWithFormat:@"神奇海洋：拼图集齐，已自动欢迎伙伴【%@】回家", fishName]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self triggerOceanSeaAreaDetailQuery];
            });
        }
        return;
    }
    
    // E2. createSeaAreaExtraCollect 开启限时挑战（神秘海域）回包
    if ([respId containsString:@"rpc_ocean_extra_"] || [data[@"seaAreaExtraCollectVO"] isKindOfClass:NSDictionary.class]) {
        if ([data[@"seaAreaExtraCollectVO"] isKindOfClass:NSDictionary.class] || [data[@"success"] boolValue]) {
            [self recordStage:@"神奇海洋：已自动开启限时挑战（神秘海域）！"];
        }
        return;
    }
    
    // F. 神奇海洋首页 queryHomePage 回包：自动收取海洋能量球 (bubbleVOList) 与开启惊喜拼图 (ipVO.surprisePieceNum)
    NSArray *oceanBubbles = [data[@"bubbleVOList"] isKindOfClass:NSArray.class] ? data[@"bubbleVOList"] : nil;
    if (oceanBubbles.count && self.enableCleanOcean) {
        double bDelay = 0.2;
        NSInteger collectCount = 0;
        for (id bObj in oceanBubbles) {
            if (![bObj isKindOfClass:NSDictionary.class]) continue;
            if (![bObj[@"channel"] isEqualToString:@"ocean"]) continue;
            if (![bObj[@"collectStatus"] isEqualToString:@"AVAILABLE"]) continue;
            long long bid = [bObj[@"id"] longLongValue];
            NSString *bUid = [NSString stringWithFormat:@"%@", bObj[@"userId"] ?: (self.myUserId ?: @"")];
            if (bid > 0 && bUid.length) {
                collectCount++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(bDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    PSDJsBridge *b = self.oceanBridge ?: self.jsBridge;
                    if (!b) return;
                    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSString *rn = [AntForestManager getNumberRandom:15];
                    NSString *u = (b == self.oceanBridge && self.oceanH5Url.length) ? self.oceanH5Url : ([self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
                    NSString *argCollectOceanE = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.collectEnergy\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bubbleIds\":[%lld],\"channel\":\"ocean\",\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\",\"userId\":\"%@\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_energy_%@.%@\"}]", bid, ts, rn, bUid, ts, rn];
                    [self safeFlushBridge:b message:argCollectOceanE url:u];
                });
                bDelay += 0.4;
            }
        }
        if (collectCount > 0) {
            [self recordStage:[NSString stringWithFormat:@"神奇海洋：检测到 %ld 个可收海洋能量球，正在后台自动收取...", (long)collectCount]];
        }
    }
    NSDictionary *oceanUserInfo = [data[@"userInfoVO"] isKindOfClass:NSDictionary.class] ? data[@"userInfoVO"] : nil;
    NSDictionary *ipVO = [oceanUserInfo[@"ipVO"] isKindOfClass:NSDictionary.class] ? oceanUserInfo[@"ipVO"] : nil;
    if (ipVO && [ipVO[@"surprisePieceNum"] integerValue] > 0 && self.enableCleanOcean) {
        static NSTimeInterval sLastOceanSurpriseTime = 0;
        NSTimeInterval nowS = [[NSDate date] timeIntervalSince1970];
        if (nowS - sLastOceanSurpriseTime >= 30.0) {
            sLastOceanSurpriseTime = nowS;
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)(nowS * 1000)];
            NSString *rn = [AntForestManager getNumberRandom:15];
            NSString *argSurprise = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.ipOpenSurprise\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"uniqueId\":\"%@%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_ocean_surprise_%@.%@\"}]", ts, rn, ts, rn];
            [self safeFlushBridge:bridge message:argSurprise url:urlOcean];
        }
    }
    
    // G. 实时清理回包 cleanRewardVOS / surpriseRewardVOS：检查拼图集齐立即迎回
    NSArray *rewards = [data[@"cleanRewardVOS"] isKindOfClass:NSArray.class] ? data[@"cleanRewardVOS"] : ([data[@"surpriseRewardVOS"] isKindOfClass:NSArray.class] ? data[@"surpriseRewardVOS"] : nil);
    if (rewards.count) {
        for (id rObj in rewards) {
            if (![rObj isKindOfClass:NSDictionary.class]) continue;
            NSArray *attach = [rObj[@"attachRewardBOList"] isKindOfClass:NSArray.class] ? rObj[@"attachRewardBOList"] : nil;
            if (!attach.count || ![rObj[@"unlock"] boolValue]) continue;
            BOOL allPiecesReady = YES;
            for (id pObj in attach) {
                if (![pObj isKindOfClass:NSDictionary.class] || [pObj[@"count"] integerValue] <= 0) {
                    allPiecesReady = NO;
                    break;
                }
            }
            if (allPiecesReady) {
                NSString *fid = [NSString stringWithFormat:@"%@", rObj[@"id"] ?: @""];
                if (fid.length) {
                    [self triggerOceanCombineFish:fid];
                }
            }
        }
    }
}

static NSString *sLastQueriedSceneCode = nil;

-(void)queryAIFishTaskList {
    [self queryAIFishTaskListWithForce:NO];
}

-(void)queryAIFishTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoAIFish) return;
    PSDJsBridge *bridge = self.aiFishBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    sLastQueriedSceneCode = @"ANTAIFISH";
    
    static NSTimeInterval lastQueryAIFishTaskListTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryAIFishTaskListTime < 2.0)) return;
    lastQueryAIFishTaskListTime = now;
    
    [self notifyActiveH5PageToRefresh];
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *urlAIFish = self.aiFishH5Url ?: [self effectiveUrlForBridge:bridge] ?: [self effectiveUrlForSceneCode:@"ANTAIFISH"];
    
    NSLog(@"[AntForestPort] AI摸鱼：正在拉取摸鱼任务与涂鸦机会...");
    
    // 1. ANTAIFISH (每日赠送摸鱼次数、看15s视频等真实摸鱼任务)
    NSString *argFish1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTAIFISH\",\"source\":\"ANTAIFISH\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argFish1 url:urlAIFish];
    
    // 2. ANTAIFISH_RESCUE_AND_RESTORE (去除涂鸦/救助小鱼任务，支持森林首页后台直接拉取)
    NSString *argFishRescue = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTAIFISH_RESCUE_AND_RESTORE\",\"source\":\"ANTAIFISH\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argFishRescue url:urlAIFish];
    
    // 3. 首页后台自动摸鱼状态查询（alipay.antaifish.h5.homepage，有次数将在回包中自动调用 touchfish 摸鱼领能量 + 救鱼 + 收被赞能量）
    static NSTimeInterval sLastAIFishHomepageQuery = 0;
    if (force || (now - sLastAIFishHomepageQuery >= 300.0)) {
        sLastAIFishHomepageQuery = now;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *tsFish = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *uidFish = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
            NSString *argFishHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.homepage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uidFish, tsFish, [AntForestManager getNumberRandom:15]];
            [self safeFlushBridge:bridge message:argFishHome url:urlAIFish];
        });
        // 4. 心动小鱼点赞赚能量（alipay.antaifish.h5.queryNeedAppraiseFishList，每日达上限后自动停止）
        if (![gDailyCompletedTasks containsObject:@"AIFISH_LIKE_LIMIT"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSString *tsLike = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSString *uidLike = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                NSString *argLikeList = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.queryNeedAppraiseFishList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uidLike, tsLike, [AntForestManager getNumberRandom:15]];
                [self safeFlushBridge:bridge message:argLikeList url:urlAIFish];
            });
        }
    }
}

-(void)queryDodoTaskList {
    [self queryDodoTaskListWithForce:NO];
}

static NSString *sDodoCollectDoneDate = nil;

-(void)queryDodoTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoDodoTasks) return;
    PSDJsBridge *bridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    sLastQueriedSceneCode = @"ANTDODO_TASK";
    
    static NSTimeInterval lastQueryDodoTaskListTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryDodoTaskListTime < 2.0)) return;
    lastQueryDodoTaskListTime = now;
    
    [self notifyActiveH5PageToRefresh];
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *urlDodo = self.dodoH5Url ?: [self effectiveUrlForBridge:bridge] ?: [self effectiveUrlForSceneCode:@"ANTDODO_TASK"];
    
    NSLog(@"[AntForestPort] 神奇物种：正在拉取物种日常任务、抽卡状态与道具奖励...");
    
    // 1. OpenGreen 通用任务网关拉取 ANTDODO_TASK
    NSString *argDodoOg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTDODO_TASK\",\"source\":\"ANTDODO\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argDodoOg url:urlDodo];
    
    // 2. 同步调用神奇物种专属任务列表接口（真实接口名 alipay.antdodo.rpc.h5.taskList，支持在森林首页直接拉全，无需点进神奇物种页）
    NSString *argDodoNative = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antdodo.rpc.h5.taskList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argDodoNative url:urlDodo];
    
    // 3. 拉取神奇物种首页状态（alipay.antdodo.rpc.h5.homePage），自动检查并消耗今日免费抽卡次数（周一~周五 1 次，周六日 2 次）
    NSString *todayStr = getCurrentDateString();
    static NSTimeInterval sLastDodoHomeQueryTime = 0;
    if (![sDodoCollectDoneDate isEqualToString:todayStr] && (force || (now - sLastDodoHomeQueryTime >= 30.0))) {
        sLastDodoHomeQueryTime = now;
        NSString *argDodoHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antdodo.rpc.h5.homePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argDodoHome url:urlDodo];
    }
}

// ----------------------------------------------------
// 后台纯 RPC 能量雨（对齐 Sesame-GR：每日 1 场 + 方式 B 仅向指定名单好友赠送得第 2 场）
// ----------------------------------------------------

static NSString *sEnergyRainDoneDate = nil;
static NSString *sEnergyRainGrantCheckedDate = nil;
static BOOL sEnergyRainHomePending = NO;
static BOOL sEnergyRainInProgress = NO;
static BOOL sEnergyRainSettlePending = NO;
static BOOL sEnergyRainGrantListPending = NO;
static BOOL sEnergyRainGrantPending = NO;
static BOOL sEnergyRainCanGrantToday = NO;
static NSInteger sPendingEnergyRainSum = 0;
static NSString *sPendingEnergyRainGrantName = nil;

-(void)runBackgroundEnergyRainWithForce:(BOOL)force {
    if (!self.enableAutoRain || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    NSString *today = getCurrentDateString();
    if ([sEnergyRainDoneDate isEqualToString:today]) return;
    if (sEnergyRainInProgress) return;
    static NSTimeInterval sLastRainQueryTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - sLastRainQueryTime < 60.0)) return;
    sLastRainQueryTime = now;
    sEnergyRainHomePending = YES;
    
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryEnergyRainHome\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"20250821\"}],\"getResponse\":true},\"callbackId\":\"rpc_rain_home_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argHome url:urlHome];
}

-(void)handleEnergyRainRpcResponse:(id)args respId:(NSString *)respId {
    if (!self.enableAutoRain || ![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *data = [args[@"resData"] isKindOfClass:NSDictionary.class] ? args[@"resData"] : args;
    if (![data isKindOfClass:NSDictionary.class]) return;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *today = getCurrentDateString();
    BOOL isOk = [data[@"success"] boolValue] || [[NSString stringWithFormat:@"%@", data[@"resultCode"] ?: @""] isEqualToString:@"SUCCESS"];
    
    // 1. queryEnergyRainHome 回包（按载荷字段 canPlayToday / canGrantStatus 匹配）
    if ([respId containsString:@"rpc_rain_home_"] || (sEnergyRainHomePending && (data[@"canPlayToday"] != nil || data[@"canGrantStatus"] != nil))) {
        sEnergyRainHomePending = NO;
        if (!isOk) return;
        BOOL canPlayToday = [data[@"canPlayToday"] boolValue];
        BOOL canGrantStatus = [data[@"canGrantStatus"] boolValue];
        sEnergyRainCanGrantToday = canGrantStatus;
        if (canPlayToday && !sEnergyRainInProgress) {
            sEnergyRainInProgress = YES;
            [self recordStage:@"能量雨：检测到今日可玩场次，正在后台自动开局..."];
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *argStart = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.startEnergyRain\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"version\":\"20250821\"}],\"getResponse\":true},\"callbackId\":\"rpc_rain_start_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:bridge message:argStart url:urlHome];
        } else if (canGrantStatus && ![sEnergyRainGrantCheckedDate isEqualToString:today]) {
            sEnergyRainGrantCheckedDate = today;
            if (self.energyRainGrantFriends.count > 0) {
                sEnergyRainGrantListPending = YES;
                [self recordStage:@"能量雨：检测到可赠送好友获取第 2 次机会，正在查询可赠送列表..."];
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSString *argList = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryEnergyRainCanGrantList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{}],\"getResponse\":true},\"callbackId\":\"rpc_rain_grantlist_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
                [self safeFlushBridge:bridge message:argList url:urlHome];
            } else {
                sEnergyRainDoneDate = today;
                [self recordStage:@"能量雨：今日场次已完成（未配置赠送好友名单，按设置跳过赠送）"];
            }
        } else if (!canPlayToday) {
            if (![sEnergyRainDoneDate isEqualToString:today]) {
                sEnergyRainDoneDate = today;
                [self recordStage:@"能量雨：已检查今日能量雨状态，今日暂无可用场次"];
            }
        }
        return;
    }
    
    // 2. startEnergyRain 回包：解析雨滴列表求和，5 秒后满分结算
    if ([respId containsString:@"rpc_rain_start_"] || (sEnergyRainInProgress && [data[@"difficultyInfo"] isKindOfClass:NSDictionary.class] && [data[@"token"] isKindOfClass:NSString.class])) {
        NSString *token = [data[@"token"] isKindOfClass:NSString.class] ? data[@"token"] : @"";
        NSDictionary *diffInfo = [data[@"difficultyInfo"] isKindOfClass:NSDictionary.class] ? data[@"difficultyInfo"] : nil;
        NSArray *bubbleEnergyList = [diffInfo[@"bubbleEnergyList"] isKindOfClass:NSArray.class] ? diffInfo[@"bubbleEnergyList"] : nil;
        if (!isOk || !token.length || !bubbleEnergyList.count) {
            sEnergyRainInProgress = NO;
            return;
        }
        NSInteger sum = 0;
        for (id val in bubbleEnergyList) {
            if ([val respondsToSelector:@selector(integerValue)]) {
                sum += [val integerValue];
            }
        }
        if (sum <= 0) {
            sEnergyRainInProgress = NO;
            return;
        }
        sPendingEnergyRainSum = sum;
        [self recordStage:[NSString stringWithFormat:@"能量雨：后台开局成功（本局满额 %ldg），等待 5 秒后自动满分结算...", (long)sum]];
        NSString *capturedToken = [token copy];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PSDJsBridge *b = self.jsBridge;
            if (!b) {
                sEnergyRainInProgress = NO;
                return;
            }
            sEnergyRainSettlePending = YES;
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            NSString *argSettle = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.energyRainSettlement\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"activityPropNums\":0,\"saveEnergy\":%ld,\"token\":\"%@\",\"version\":\"20250821\"}],\"getResponse\":true},\"callbackId\":\"rpc_rain_settle_%@.%@\"}]", (long)sum, capturedToken, ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:b message:argSettle url:u];
        });
        return;
    }
    
    // 3. energyRainSettlement 回包：落账后 1.5s 复查首页（推进送好友或第 2 场）
    if ([respId containsString:@"rpc_rain_settle_"] || sEnergyRainSettlePending) {
        sEnergyRainSettlePending = NO;
        sEnergyRainInProgress = NO;
        if (isOk) {
            NSInteger gained = [data[@"saveEnergy"] integerValue] > 0 ? [data[@"saveEnergy"] integerValue] : sPendingEnergyRainSum;
            [self recordStage:[NSString stringWithFormat:@"能量雨：后台自动满分收取成功，获得 %ldg 绿色能量", (long)gained]];
        }
        sPendingEnergyRainSum = 0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self runBackgroundEnergyRainWithForce:YES];
        });
        return;
    }
    
    // 4. queryEnergyRainCanGrantList 回包（严格方式 B：仅赠送已勾选名单中的可赠送好友）
    if ([respId containsString:@"rpc_rain_grantlist_"] || (sEnergyRainGrantListPending && [data[@"grantInfos"] isKindOfClass:NSArray.class])) {
        sEnergyRainGrantListPending = NO;
        if (!isOk) return;
        NSArray *grantInfos = [data[@"grantInfos"] isKindOfClass:NSArray.class] ? data[@"grantInfos"] : nil;
        NSSet *allowedSet = [NSSet setWithArray:self.energyRainGrantFriends ?: @[]];
        NSString *targetUid = nil;
        NSString *targetName = nil;
        for (id obj in grantInfos) {
            if (![obj isKindOfClass:NSDictionary.class]) continue;
            if (![obj[@"canGrantedStatus"] boolValue]) continue;
            NSString *uid = [NSString stringWithFormat:@"%@", obj[@"userId"] ?: @""];
            if (uid.length && [allowedSet containsObject:uid]) {
                targetUid = uid;
                NSDictionary *contact = self.friendsName[uid];
                targetName = [AntForestManager extractNameFromDictionary:contact];
                if (!targetName.length) targetName = [obj[@"userName"] isKindOfClass:NSString.class] ? obj[@"userName"] : @"指定好友";
                break;
            }
        }
        if (targetUid.length) {
            sEnergyRainGrantPending = YES;
            sPendingEnergyRainGrantName = [targetName copy];
            [self recordStage:[NSString stringWithFormat:@"能量雨：正在向指定好友“%@”赠送能量雨机会...", targetName]];
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *argGrant = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.grantEnergyRainChance\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"targetUserId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_rain_grant_%@.%@\"}]", targetUid, ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:bridge message:argGrant url:urlHome];
        } else {
            sEnergyRainDoneDate = today;
            [self recordStage:@"能量雨：指定赠送名单中暂无今日可赠送的好友，已跳过赠送"];
        }
        return;
    }
    
    // 5. grantEnergyRainChance 回包：赠送成功后复查首页启动第 2 场
    if ([respId containsString:@"rpc_rain_grant_"] || sEnergyRainGrantPending) {
        sEnergyRainGrantPending = NO;
        if (isOk) {
            [self recordStage:[NSString stringWithFormat:@"能量雨：已成功赠送好友“%@”能量雨机会，准备启动第 2 场...", sPendingEnergyRainGrantName ?: @"指定好友"]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self runBackgroundEnergyRainWithForce:YES];
            });
        } else {
            sEnergyRainDoneDate = today;
            [self recordStage:@"能量雨：赠送好友机会未成功，今日不再重试"];
        }
        return;
    }
}

// ----------------------------------------------------
// 后台纯 RPC 赚能量打地鼠（6秒拼手速，对齐 Sesame-GR 兼容稳妥模式）
// ----------------------------------------------------

static NSString *sWhackMoleDoneDate = nil;
static BOOL sWhackMoleStartPending = NO;
static BOOL sWhackMoleSettlePending = NO;
static BOOL sWhackMoleInProgress = NO;

-(void)runBackgroundWhackMoleWithForce:(BOOL)force {
    if (!self.enableAutoEarn || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    NSString *today = getCurrentDateString();
    if ([sWhackMoleDoneDate isEqualToString:today]) return;
    if (sWhackMoleInProgress) return;
    static NSTimeInterval sLastMoleStartTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - sLastMoleStartTime < 60.0)) return;
    sLastMoleStartTime = now;
    sWhackMoleInProgress = YES;
    sWhackMoleStartPending = YES;
    
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argStart = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.startWhackMole\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"senlinguangchangdadishu\"}],\"getResponse\":true},\"callbackId\":\"rpc_mole_start_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argStart url:urlHome];
}

-(void)handleWhackMoleRpcResponse:(id)args respId:(NSString *)respId {
    if (!self.enableAutoEarn || ![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *data = [args[@"resData"] isKindOfClass:NSDictionary.class] ? args[@"resData"] : args;
    if (![data isKindOfClass:NSDictionary.class]) return;
    NSString *today = getCurrentDateString();
    BOOL isOk = [data[@"success"] boolValue] || [[NSString stringWithFormat:@"%@", data[@"resultCode"] ?: @""] isEqualToString:@"SUCCESS"];
    
    // 1. startWhackMole 回包：解析带能量球的地鼠逐个击打，5.8 秒后结算剩余地鼠
    if ([respId containsString:@"rpc_mole_start_"] || (sWhackMoleStartPending && ([data[@"moleInfo"] isKindOfClass:NSArray.class] || data[@"canPlayMore"] != nil || !isOk))) {
        sWhackMoleStartPending = NO;
        NSString *token = [data[@"token"] isKindOfClass:NSString.class] ? data[@"token"] : @"";
        NSArray *moleInfoArray = [data[@"moleInfo"] isKindOfClass:NSArray.class] ? data[@"moleInfo"] : nil;
        if (!isOk || !token.length || !moleInfoArray.count) {
            sWhackMoleInProgress = NO;
            sWhackMoleDoneDate = today;
            NSString *desc = [data[@"resultDesc"] isKindOfClass:NSString.class] ? data[@"resultDesc"] : @"今日已玩过";
            [self recordStage:[NSString stringWithFormat:@"打地鼠：今日暂无可用场次（%@）", desc]];
            return;
        }
        NSMutableArray<NSNumber *> *allMoleIds = [NSMutableArray array];
        NSMutableArray<NSNumber *> *bubbleMoleIds = [NSMutableArray array];
        for (id obj in moleInfoArray) {
            if (![obj isKindOfClass:NSDictionary.class]) continue;
            NSNumber *mid = obj[@"id"];
            if (![mid respondsToSelector:@selector(longLongValue)]) continue;
            [allMoleIds addObject:mid];
            if (obj[@"bubbleId"] != nil && obj[@"bubbleId"] != (id)[NSNull null]) {
                [bubbleMoleIds addObject:mid];
            }
        }
        [self recordStage:[NSString stringWithFormat:@"打地鼠：后台 6 秒拼手速开局成功（共 %lu 只，含 %lu 只能量球地鼠），正在模拟击打...", (unsigned long)allMoleIds.count, (unsigned long)bubbleMoleIds.count]];
        
        NSString *capturedToken = [token copy];
        double offset = 0.25;
        for (NSNumber *mid in bubbleMoleIds) {
            long long moleIdVal = [mid longLongValue];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(offset * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                PSDJsBridge *b = self.jsBridge;
                if (!b) return;
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
                NSString *argHit = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.whackMole\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"moleId\":%lld,\"source\":\"senlinguangchangdadishu\",\"token\":\"%@\",\"version\":\"20250821\"}],\"getResponse\":true},\"callbackId\":\"rpc_mole_hit_%@.%@\"}]", moleIdVal, capturedToken, ts, [AntForestManager getNumberRandom:12]];
                [self safeFlushBridge:b message:argHit url:u];
            });
            offset += 0.15 + (arc4random_uniform(130) / 1000.0);
        }
        
        NSSet *bubbleSet = [NSSet setWithArray:bubbleMoleIds];
        NSMutableArray<NSString *> *remainingStrs = [NSMutableArray array];
        for (NSNumber *mid in allMoleIds) {
            if (![bubbleSet containsObject:mid]) {
                [remainingStrs addObject:[NSString stringWithFormat:@"%lld", [mid longLongValue]]];
                if (remainingStrs.count >= 15) break;
            }
        }
        NSString *moleIdListJson = [NSString stringWithFormat:@"[%@]", [remainingStrs componentsJoinedByString:@","]];
        double settleDelay = MAX(5.8, offset + 0.5);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(settleDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PSDJsBridge *b = self.jsBridge;
            if (!b) {
                sWhackMoleInProgress = NO;
                return;
            }
            sWhackMoleSettlePending = YES;
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            NSString *argSettle = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.settlementWhackMole\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"moleIdList\":%@,\"settlementScene\":\"NORMAL\",\"source\":\"senlinguangchangdadishu\",\"token\":\"%@\",\"version\":\"20250821\"}],\"getResponse\":true},\"callbackId\":\"rpc_mole_settle_%@.%@\"}]", moleIdListJson, capturedToken, ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:b message:argSettle url:u];
        });
        return;
    }
    
    // 2. settlementWhackMole 回包
    if ([respId containsString:@"rpc_mole_settle_"] || (sWhackMoleSettlePending && (data[@"totalEnergy"] != nil || data[@"canPlayMore"] != nil))) {
        sWhackMoleSettlePending = NO;
        sWhackMoleInProgress = NO;
        sWhackMoleDoneDate = today;
        if (isOk) {
            NSInteger totalEnergy = [data[@"totalEnergy"] integerValue];
            [self recordStage:[NSString stringWithFormat:@"打地鼠：后台 6 秒拼手速结算成功，共获得 %ldg 绿色能量", (long)totalEnergy]];
        } else {
            [self recordStage:@"打地鼠：后台 6 秒拼手速本轮已结束"];
        }
        return;
    }
}

// ----------------------------------------------------
// 光盘行动与绿色生活打卡（参考 Sesame-GR EcoLifeRpcCall，森林首页后台纯 RPC）
// ----------------------------------------------------

static NSString *sEcoLifeDoneDate = nil;
static NSString *sEcoLifeNoPhotoLoggedDate = nil;
static NSString *sEcoLifeAlreadyDoneLoggedDate = nil;
static NSString *sEcoLifeDayPoint = nil;
static BOOL sEcoLifeInProgress = NO;
static NSTimeInterval sEcoLifeInProgressAt = 0;
static BOOL sEcoLifeHomePending = NO;
static BOOL sEcoLifeOpenPending = NO;
static BOOL sEcoLifeDishQueryPending = NO;
static BOOL sEcoLifeUploadBeforePending = NO;
static BOOL sEcoLifeUploadAfterPending = NO;
static BOOL sEcoLifeDishTickPending = NO;

static NSString *extractEcoLifeImageIdFromUrl(NSString *urlStr) {
    if (![urlStr isKindOfClass:NSString.class] || !urlStr.length) return nil;
    NSRange imgRange = [urlStr rangeOfString:@"img/"];
    NSRange origRange = [urlStr rangeOfString:@"/original"];
    if (imgRange.location == NSNotFound || origRange.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(imgRange);
    if (origRange.location <= start) return nil;
    NSString *imageId = [urlStr substringWithRange:NSMakeRange(start, origRange.location - start)];
    return imageId.length ? imageId : nil;
}

-(void)sendEcoLifeUploadDishImage:(NSString *)operateType imageId:(NSString *)imageId dayPoint:(NSString *)dayPoint {
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge || !operateType.length || !imageId.length || !dayPoint.length) {
        sEcoLifeInProgress = NO;
        return;
    }
    BOOL isBefore = [operateType isEqualToString:@"BEFORE_MEALS"];
    double conf1 = isBefore ? 0.16571736 : 0.00040030346;
    double conf2 = isBefore ? 0.07448776 : 0.99891376;
    double conf3 = isBefore ? 0.7597949 : 0.0006858421;
    NSString *imageUrl = [NSString stringWithFormat:@"https://mdn.alipayobjects.com/afts/img/%@/original?bz=APM_20000067", imageId];
    NSArray *pos = @[@(1.0002995), @(0.22104378), @(0.0011976048), @(0.77727276)];
    NSDictionary *uploadParamMap = @{
        @"AIResult": @[
            @{@"conf": @(conf1), @"kvPair": @NO, @"label": @"other", @"pos": pos, @"value": @""},
            @{@"conf": @(conf2), @"kvPair": @NO, @"label": @"guangpan", @"pos": pos, @"value": @""},
            @{@"conf": @(conf3), @"kvPair": @NO, @"label": @"feiguangpan", @"pos": pos, @"value": @""}
        ],
        @"existAIResult": @YES,
        @"imageId": imageId,
        @"imageUrl": imageUrl,
        @"operateType": operateType
    };
    NSDictionary *reqObj = @{
        @"channel": @"ALIPAY",
        @"dayPoint": dayPoint,
        @"source": @"photo-comparison",
        @"uploadParamMap": uploadParamMap
    };
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *cbPrefix = isBefore ? @"rpc_ecolife_upload_before_" : @"rpc_ecolife_upload_after_";
    NSDictionary *payload = @{
        @"handlerName": @"rpc",
        @"data": @{
            @"operationType": @"alipay.ecolife.rpc.h5.uploadDishImage",
            @"showError": @NO,
            @"showLoading": @NO,
            @"requestData": @[reqObj],
            @"getResponse": @YES
        },
        @"callbackId": [NSString stringWithFormat:@"%@%@.%@", cbPrefix, ts, [AntForestManager getNumberRandom:12]]
    };
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
    if (!jsonData) {
        sEcoLifeInProgress = NO;
        return;
    }
    NSString *msg = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    if (isBefore) {
        sEcoLifeUploadBeforePending = YES;
    } else {
        sEcoLifeUploadAfterPending = YES;
    }
    [self safeFlushBridge:bridge message:msg url:urlHome];
}

-(void)sendEcoLifeQueryDishWithDayPoint:(NSString *)dayPoint {
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge || !dayPoint.length) {
        sEcoLifeInProgress = NO;
        return;
    }
    sEcoLifeDishQueryPending = YES;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argDish = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.queryDish\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"channel\":\"ALIPAY\",\"dayPoint\":\"%@\",\"source\":\"renwuGD\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_dish_%@.%@\"}]", dayPoint, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argDish url:urlHome];
}

-(void)runBackgroundEcoLifeWithForce:(BOOL)force {
    if (!self.enableAutoEcoLife || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    NSString *today = getCurrentDateString();
    if ([sEcoLifeDoneDate isEqualToString:today]) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (sEcoLifeInProgress && (now - sEcoLifeInProgressAt < 45.0)) return;
    static NSTimeInterval sLastEcoLifeStartTime = 0;
    if (!force && (now - sLastEcoLifeStartTime < 120.0)) return;
    sLastEcoLifeStartTime = now;
    sEcoLifeInProgress = YES;
    sEcoLifeInProgressAt = now;
    sEcoLifeHomePending = YES;
    sEcoLifeOpenPending = NO;
    sEcoLifeDishQueryPending = NO;
    sEcoLifeUploadBeforePending = NO;
    sEcoLifeUploadAfterPending = NO;
    sEcoLifeDishTickPending = NO;
    
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.queryHomePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"channel\":\"ALIPAY\",\"source\":\"search_brandbox\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_home_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argHome url:urlHome];
}

-(void)handleEcoLifeRpcResponse:(id)args respId:(NSString *)respId {
    if (![args isKindOfClass:NSDictionary.class]) return;
    NSDictionary *resData = [args[@"resData"] isKindOfClass:NSDictionary.class] ? args[@"resData"] : args;
    if (![resData isKindOfClass:NSDictionary.class]) return;
    NSDictionary *innerData = [resData[@"data"] isKindOfClass:NSDictionary.class] ? resData[@"data"] : nil;
    NSString *today = getCurrentDateString();
    NSString *resultCode = [NSString stringWithFormat:@"%@", resData[@"resultCode"] ?: @""];
    BOOL isOk = [resData[@"success"] boolValue] || [resultCode isEqualToString:@"SUCCESS"] || [resultCode isEqualToString:@"100"] || [resultCode isEqualToString:@"100000000"];
    
    // 被动或主动捕获光盘行动餐前/餐后照片 ID 并持久化
    if (innerData) {
        NSString *beforeUrl = [innerData[@"beforeMealsImageUrl"] isKindOfClass:NSString.class] ? innerData[@"beforeMealsImageUrl"] : nil;
        NSString *afterUrl = [innerData[@"afterMealsImageUrl"] isKindOfClass:NSString.class] ? innerData[@"afterMealsImageUrl"] : nil;
        NSString *beforeId = extractEcoLifeImageIdFromUrl(beforeUrl);
        NSString *afterId = extractEcoLifeImageIdFromUrl(afterUrl);
        if (beforeId.length && afterId.length) {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            NSString *oldBefore = [defaults stringForKey:@"ecoLifeDishBeforeImageId"];
            NSString *oldAfter = [defaults stringForKey:@"ecoLifeDishAfterImageId"];
            if (![oldBefore isEqualToString:beforeId] || ![oldAfter isEqualToString:afterId]) {
                [defaults setObject:beforeId forKey:@"ecoLifeDishBeforeImageId"];
                [defaults setObject:afterId forKey:@"ecoLifeDishAfterImageId"];
                [defaults synchronize];
                [self recordStage:@"光盘行动：已自动捕获并缓存餐前/餐后照片ID，后续每日将自动打卡"];
            }
        }
    }
    
    if (!self.enableAutoEcoLife) return;
    
    // 1. queryHomePage 回包：检查是否已开通绿色行动，再做日常绿色打卡 + 光盘查询
    if ([respId containsString:@"rpc_ecolife_home_"] || (sEcoLifeHomePending && innerData && (innerData[@"actionListVO"] != nil || innerData[@"openStatus"] != nil))) {
        sEcoLifeHomePending = NO;
        if (!isOk || !innerData) {
            sEcoLifeInProgress = NO;
            return;
        }
        BOOL openStatus = [innerData[@"openStatus"] boolValue];
        if (!openStatus) {
            [self recordStage:@"绿色打卡：检测到尚未开通绿色行动，正在后台自动开通..."];
            sEcoLifeOpenPending = YES;
            PSDJsBridge *b = self.jsBridge;
            if (!b) { sEcoLifeInProgress = NO; return; }
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            NSString *argOpen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.openEcolife\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"channel\":\"ALIPAY\",\"source\":\"renwuGD\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_open_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:b message:argOpen url:u];
            return;
        }
        
        NSString *dayPoint = [innerData[@"dayPoint"] isKindOfClass:NSString.class] ? innerData[@"dayPoint"] : today;
        sEcoLifeDayPoint = [dayPoint copy];
        NSArray *actionListVO = [innerData[@"actionListVO"] isKindOfClass:NSArray.class] ? innerData[@"actionListVO"] : nil;
        
        // 1a. 先串行执行非光盘的绿色生活打卡项（避免与后续光盘 uploadDishImage 回包竞态）
        NSMutableArray<NSDictionary *> *pendingTicks = [NSMutableArray array];
        for (id vo in actionListVO) {
            if (![vo isKindOfClass:NSDictionary.class]) continue;
            NSArray *items = [vo[@"actionItemList"] isKindOfClass:NSArray.class] ? vo[@"actionItemList"] : nil;
            for (id item in items) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *actionId = [item[@"actionId"] isKindOfClass:NSString.class] ? item[@"actionId"] : nil;
                if (!actionId.length || [actionId isEqualToString:@"photoguangpan"]) continue;
                if ([item[@"actionStatus"] boolValue]) continue;
                NSString *actionName = [item[@"actionName"] isKindOfClass:NSString.class] ? item[@"actionName"] : actionId;
                [pendingTicks addObject:@{@"actionId": actionId, @"actionName": actionName}];
            }
        }
        
        if (pendingTicks.count > 0) {
            [self recordStage:[NSString stringWithFormat:@"绿色打卡：正在后台完成 %lu 项绿色生活打卡...", (unsigned long)pendingTicks.count]];
        }
        double offset = 0.2;
        for (NSDictionary *tickItem in pendingTicks) {
            NSString *aid = tickItem[@"actionId"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(offset * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                PSDJsBridge *b = self.jsBridge;
                if (!b) return;
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
                NSString *argTick = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.tick\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"actionId\":\"%@\",\"channel\":\"ALIPAY\",\"dayPoint\":\"%@\",\"generateEnergy\":false,\"source\":\"source\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_tick_%@.%@\"}]", aid, dayPoint, ts, [AntForestManager getNumberRandom:12]];
                [self safeFlushBridge:b message:argTick url:u];
            });
            offset += 0.6;
        }
        
        // 1b. 等日常绿色打卡发完后查询光盘行动状态
        double dishDelay = pendingTicks.count ? (offset + 0.8) : 0.3;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dishDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendEcoLifeQueryDishWithDayPoint:dayPoint];
        });
        return;
    }
    
    // 2. openEcolife 回包：开通成功后重新查询主页
    if ([respId containsString:@"rpc_ecolife_open_"] || (sEcoLifeOpenPending && innerData && innerData[@"opResult"] != nil)) {
        sEcoLifeOpenPending = NO;
        if (isOk && [innerData[@"opResult"] boolValue]) {
            [self recordStage:@"绿色打卡：绿色行动自动开通成功，开始拉取打卡与光盘状态..."];
            sEcoLifeHomePending = YES;
            PSDJsBridge *b = self.jsBridge;
            if (!b) { sEcoLifeInProgress = NO; return; }
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            NSString *argHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.queryHomePage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"channel\":\"ALIPAY\",\"source\":\"search_brandbox\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_home_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:b message:argHome url:u];
        } else {
            sEcoLifeInProgress = NO;
        }
        return;
    }
    
    // 3. queryDish 回包：今日已完成则收尾，否则复用本地缓存的餐前/餐后照片 ID 上传
    if ([respId containsString:@"rpc_ecolife_dish_"] || (sEcoLifeDishQueryPending && innerData && innerData[@"status"] != nil)) {
        sEcoLifeDishQueryPending = NO;
        if (!isOk || !innerData) {
            sEcoLifeInProgress = NO;
            return;
        }
        NSString *status = [innerData[@"status"] isKindOfClass:NSString.class] ? innerData[@"status"] : @"";
        if ([status isEqualToString:@"SUCCESS"]) {
            sEcoLifeInProgress = NO;
            sEcoLifeDoneDate = today;
            if (![sEcoLifeAlreadyDoneLoggedDate isEqualToString:today]) {
                sEcoLifeAlreadyDoneLoggedDate = today;
                [self recordStage:@"光盘行动：今日已完成光盘打卡"];
            }
            return;
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *beforeId = [defaults stringForKey:@"ecoLifeDishBeforeImageId"];
        NSString *afterId = [defaults stringForKey:@"ecoLifeDishAfterImageId"];
        if (!beforeId.length || !afterId.length) {
            sEcoLifeInProgress = NO;
            if (![sEcoLifeNoPhotoLoggedDate isEqualToString:today]) {
                sEcoLifeNoPhotoLoggedDate = today;
                [self recordStage:@"光盘行动：尚未缓存照片ID，请先手动完成一次光盘打卡（完成后将自动记住并每日自动复打）"];
            }
            return;
        }
        NSString *dayPoint = sEcoLifeDayPoint.length ? sEcoLifeDayPoint : today;
        [self recordStage:@"光盘行动：正在后台上传餐前/餐后光盘识别数据..."];
        [self sendEcoLifeUploadDishImage:@"BEFORE_MEALS" imageId:beforeId dayPoint:dayPoint];
        return;
    }
    
    // 4. uploadDishImage (餐前) 回包 → 上传餐后
    if ([respId containsString:@"rpc_ecolife_upload_before_"] || sEcoLifeUploadBeforePending) {
        sEcoLifeUploadBeforePending = NO;
        if (!isOk) {
            sEcoLifeInProgress = NO;
            [self recordStage:@"光盘行动：餐前照片提交未成功，已中止本轮"];
            return;
        }
        NSString *afterId = [[NSUserDefaults standardUserDefaults] stringForKey:@"ecoLifeDishAfterImageId"];
        NSString *dayPoint = sEcoLifeDayPoint.length ? sEcoLifeDayPoint : today;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendEcoLifeUploadDishImage:@"AFTER_MEALS" imageId:afterId dayPoint:dayPoint];
        });
        return;
    }
    
    // 5. uploadDishImage (餐后) 回包 → 提交光盘打卡 tick
    if ([respId containsString:@"rpc_ecolife_upload_after_"] || sEcoLifeUploadAfterPending) {
        sEcoLifeUploadAfterPending = NO;
        if (!isOk) {
            sEcoLifeInProgress = NO;
            [self recordStage:@"光盘行动：餐后照片提交未成功，已中止本轮"];
            return;
        }
        NSString *dayPoint = sEcoLifeDayPoint.length ? sEcoLifeDayPoint : today;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PSDJsBridge *b = self.jsBridge;
            if (!b) { sEcoLifeInProgress = NO; return; }
            sEcoLifeDishTickPending = YES;
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *u = [self effectiveUrlForBridge:b] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            NSString *argTick = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.ecolife.rpc.h5.tick\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"actionId\":\"photoguangpan\",\"channel\":\"ALIPAY\",\"dayPoint\":\"%@\",\"generateEnergy\":false,\"source\":\"renwuGD\"}],\"getResponse\":true},\"callbackId\":\"rpc_ecolife_dishtick_%@.%@\"}]", dayPoint, ts, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:b message:argTick url:u];
        });
        return;
    }
    
    // 6. tick (photoguangpan) 回包
    if ([respId containsString:@"rpc_ecolife_dishtick_"] || sEcoLifeDishTickPending) {
        sEcoLifeDishTickPending = NO;
        sEcoLifeInProgress = NO;
        if (isOk) {
            sEcoLifeDoneDate = today;
            NSString *toastMsg = [innerData[@"toastMsg"] isKindOfClass:NSString.class] ? innerData[@"toastMsg"] : @"打卡成功";
            [self recordStage:[NSString stringWithFormat:@"光盘行动：后台自动打卡完成（%@）", toastMsg]];
        } else {
            NSString *errDesc = [resData[@"resultDesc"] isKindOfClass:NSString.class] ? resData[@"resultDesc"] : @"请稍后重试";
            [self recordStage:[NSString stringWithFormat:@"光盘行动：打卡提交未通过（%@）", errDesc]];
        }
        return;
    }
}

-(void)queryLeyuanTaskList {
    [self queryLeyuanTaskListWithForce:NO];
}

-(void)queryLeyuanTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoRewardTasks) return;
    PSDJsBridge *bridge = self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    sLastQueriedSceneCode = @"ANTFOREST_LEYUAN_DAILY_TASK";
    
    static NSTimeInterval lastQueryLeyuanTaskListTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - lastQueryLeyuanTaskListTime < 2.0)) return;
    lastQueryLeyuanTaskListTime = now;
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    
    NSLog(@"[AntForestPort] 绿洲乐园：正在拉取乐园日常任务与宝箱奖励...");
    // 1. 通过 OpenGreen 通用网关拉取 ANTFOREST_LEYUAN_DAILY_TASK（完整乐园日常任务）
    NSString *argLeyuanOg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFOREST_LEYUAN_DAILY_TASK\",\"source\":\"ANTFOREST\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argLeyuanOg url:urlHome];
    
    // 2. 拉取绿洲乐园限时福利/可选玩法任务（严格对齐 Sesame-GR：sceneCode=ANTFOREST_COMMON + requestType=RPC + source=chInfo_ch_appcenter__chsub_9patch；充值类仍由 isSafeRewardTask 拦截）
    NSString *argOptionalCommon = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.charitygamecenter.queryOptionalPlay\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"bizType\":\"ANTFOREST\",\"commonDegradeFilterRequest\":{\"appMode\":\"normal\",\"deviceLevel\":\"high\",\"platform\":\"Ios\",\"unityDeviceLevel\":\"high\"},\"playTypeList\":[\"TASK_TRIGGER\",\"TOP_UP_COUPON\"],\"recentAppRecordList\":[],\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST_COMMON\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"version\":\"20241203\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argOptionalCommon url:urlHome];
    
    // 2b. 同步补发 H5 视角 queryOptionalPlay（sceneCode=ANTFOREST），双保险覆盖乐园限时福利全部任务
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
        NSString *argOptionalPlay = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.charitygamecenter.queryOptionalPlay\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"bizType\":\"ANTFOREST\",\"commonDegradeFilterRequest\":{\"appMode\":\"normal\",\"deviceLevel\":\"high\",\"initialized\":true,\"platform\":\"Ios\",\"unityDeviceLevel\":\"high\"},\"playTypeList\":[\"TASK_TRIGGER\"],\"recentAppRecordList\":[],\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFOREST\",\"source\":\"H5\",\"version\":\"12.12.30.6000\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", ts2, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argOptionalPlay url:urlHome];
    });
    
    // 3. 查询绿洲乐园游戏宝箱可开次数（有次数将在回包中自动调用 drawGameCenterAward 批量开启）
    NSString *argGameList = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.charitygamecenter.queryGameList\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"bizType\":\"ANTFOREST\",\"commonDegradeFilterRequest\":{\"deviceLevel\":\"high\",\"platform\":\"Ios\",\"unityDeviceLevel\":\"high\"},\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"version\":\"12.12.30.6000\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argGameList url:urlHome];
    
    // 3b. 对齐 Sesame-GR TaskAlternative.completeGameCenterExtras：每日自动完成游戏中心首屏浏览任务、凭证领奖与推荐位频道浮动球
    [self triggerGameCenterExtrasForScene:@"ANTFOREST"];
    
    // 4. 每日 1V1 能量挑战奖励自动领取（对齐 Sesame-GR：queryPvpHomeInfo + queryMiscInfo(energyPvpInfo) -> receivePvpRewards）
    [self runBackgroundPvpRewardCheckWithForce:force];
}

static NSString *sGameCenterExtrasDoneDate = nil;
static NSMutableSet<NSString *> *sGameCenterExtrasDoneScenes = nil;
static NSMutableSet<NSString *> *sGameCenterDoneRecommendApps = nil;

static NSString *afExtractUrlParam(NSString *url, NSString *key) {
    if (!url.length || !key.length) return @"";
    NSString *decoded = url;
    for (int i = 0; i < 2; i++) {
        NSString *pattern = [NSString stringWithFormat:@"(?:[?&]|%%3F|%%26)%@=([^&#\\s]+)", [NSRegularExpression escapedPatternForString:key]];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:decoded options:0 range:NSMakeRange(0, decoded.length)];
        if (m && m.numberOfRanges >= 2) {
            NSString *val = [decoded substringWithRange:[m rangeAtIndex:1]];
            NSString *unesc = [val stringByRemovingPercentEncoding];
            return unesc.length ? unesc : val;
        }
        NSString *next = [decoded stringByRemovingPercentEncoding];
        if (!next.length || [next isEqualToString:decoded]) break;
        decoded = next;
    }
    return @"";
}

static NSDictionary *afFindNestedDictForKey(id obj, NSString *targetKey, int depth) {
    if (!obj || depth > 5) return nil;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        if ([d[targetKey] isKindOfClass:NSDictionary.class]) return d[targetKey];
        for (id v in d.allValues) {
            NSDictionary *found = afFindNestedDictForKey(v, targetKey, depth + 1);
            if (found) return found;
        }
    } else if ([obj isKindOfClass:NSArray.class]) {
        for (id v in (NSArray *)obj) {
            NSDictionary *found = afFindNestedDictForKey(v, targetKey, depth + 1);
            if (found) return found;
        }
    }
    return nil;
}

-(void)triggerGameCenterExtrasForScene:(NSString *)sceneId {
    if (!sceneId.length || !self.enableAutoRewardTasks || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) return;
    NSString *today = getCurrentDateString();
    @synchronized(self) {
        if (![sGameCenterExtrasDoneDate isEqualToString:today]) {
            sGameCenterExtrasDoneDate = [today copy];
            sGameCenterExtrasDoneScenes = [NSMutableSet set];
            sGameCenterDoneRecommendApps = [NSMutableSet set];
        }
        if ([sGameCenterExtrasDoneScenes containsObject:sceneId]) return;
        [sGameCenterExtrasDoneScenes addObject:sceneId];
    }
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    
    // 1. 游戏中心首屏浏览任务与每日凭证查询 (queryHomePage)
    NSDictionary *homeReq = @{
        @"alreadyDisplayedGeneralDeliveryPopups": @[],
        @"channelTaskPassThrough": @"",
        @"cantShowGeneralDeliveryPopups": @[@"VOUCHER"],
        @"deviceLevel": @"high",
        @"guideType": @"",
        @"moduleId": @"",
        @"sceneId": sceneId,
        @"source": @"zmxy_mc_xctsup08",
        @"unityDeviceLevel": @"high"
    };
    NSDictionary *homePayload = @{
        @"handlerName": @"rpc",
        @"data": @{
            @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.external.gamecenter.queryHomePage",
            @"showError": @NO,
            @"showLoading": @NO,
            @"requestData": @[homeReq],
            @"getResponse": @YES
        },
        @"callbackId": [NSString stringWithFormat:@"rpc_gc_extra_home_%@.%@", ts, [AntForestManager getNumberRandom:12]]
    };
    NSData *homeData = [NSJSONSerialization dataWithJSONObject:@[homePayload] options:0 error:nil];
    if (homeData) {
        [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:homeData encoding:NSUTF8StringEncoding] url:urlHome];
    }
    
    // 2. 游戏中心推荐位查询 (queryRecommendGames -> 频道浮动球 consult + complete)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
        NSDictionary *recReq = @{
            @"sceneId": sceneId,
            @"source": @"zmxy_mc_xctsup08",
            @"creativeId": @"",
            @"topGameId": @""
        };
        NSDictionary *recPayload = @{
            @"handlerName": @"rpc",
            @"data": @{
                @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.external.gamecenter.queryRecommendGames",
                @"showError": @NO,
                @"showLoading": @NO,
                @"requestData": @[recReq],
                @"getResponse": @YES
            },
            @"callbackId": [NSString stringWithFormat:@"rpc_gc_extra_rec_%@.%@", ts2, [AntForestManager getNumberRandom:12]]
        };
        NSData *recData = [NSJSONSerialization dataWithJSONObject:@[recPayload] options:0 error:nil];
        if (recData) {
            [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:recData encoding:NSUTF8StringEncoding] url:urlHome];
        }
    });
}

-(void)handleGameCenterExtrasResponse:(NSDictionary *)dict respId:(NSString *)respId {
    if (!self.enableAutoRewardTasks || ![dict isKindOfClass:NSDictionary.class]) return;
    PSDJsBridge *bridge = self.rewardTaskBridge ?: self.jsBridge;
    if (!bridge) return;
    NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : dict;
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *sceneId = @"ANTFOREST";
    
    // A. 首屏浏览任务 (taskModule.browseTaskVO) 与每日凭证 (batchReceiveTaskPrize)
    NSDictionary *taskModule = afFindNestedDictForKey(resData, @"taskModule", 0);
    if (taskModule) {
        NSArray *browseList = nil;
        if ([taskModule[@"browseTaskVO"] isKindOfClass:NSArray.class]) {
            browseList = taskModule[@"browseTaskVO"];
        } else if ([taskModule[@"browseTaskVO"] isKindOfClass:NSDictionary.class]) {
            id tl = taskModule[@"browseTaskVO"][@"taskList"];
            if ([tl isKindOfClass:NSArray.class]) browseList = tl;
        }
        NSInteger completedCnt = 0;
        for (id itemObj in browseList) {
            if (![itemObj isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *item = (NSDictionary *)itemObj;
            NSInteger targetProgress = item[@"targetProgress"] ? [item[@"targetProgress"] integerValue] : 1;
            if (targetProgress <= 0) continue;
            NSDictionary *sceneExt = [item[@"sceneExtInfo"] isKindOfClass:NSDictionary.class] ? item[@"sceneExtInfo"] : item;
            NSDictionary *req = @{@"sceneId": sceneId, @"sceneExtInfo": sceneExt};
            NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSDictionary *payload = @{
                @"handlerName": @"rpc",
                @"data": @{
                    @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.external.gamecenter.completeBrowseTask",
                    @"showError": @NO,
                    @"showLoading": @NO,
                    @"requestData": @[req],
                    @"getResponse": @YES
                },
                @"callbackId": [NSString stringWithFormat:@"rpc_gc_browse_%@.%@", ts, [AntForestManager getNumberRandom:12]]
            };
            NSData *jd = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
            if (jd) {
                completedCnt++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(completedCnt * 0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] url:urlHome];
                });
            }
        }
        NSInteger needCert = [taskModule[@"needReceiveTaskCertCnt"] integerValue];
        if (needCert > 0 || completedCnt > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((completedCnt * 0.4 + 0.8) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                NSDictionary *payload = @{
                    @"handlerName": @"rpc",
                    @"data": @{
                        @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.external.gamecenter.batchReceiveTaskPrize",
                        @"showError": @NO,
                        @"showLoading": @NO,
                        @"requestData": @[@{@"sceneId": sceneId, @"source": @"zmxy_mc_xctsup08"}],
                        @"getResponse": @YES
                    },
                    @"callbackId": [NSString stringWithFormat:@"rpc_gc_prize_%@.%@", ts, [AntForestManager getNumberRandom:12]]
                };
                NSData *jd = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
                if (jd) {
                    [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] url:urlHome];
                }
            });
            [self recordStage:[NSString stringWithFormat:@"绿洲乐园：自动提交 %ld 项游戏中心首屏浏览与凭证领奖", (long)MAX(completedCnt, needCert)]];
        }
    }
    
    // B. 推荐位频道浮动球 (todayRecommendVO.gameList -> floatingball.consult + complete)
    NSDictionary *recommendVO = afFindNestedDictForKey(resData, @"todayRecommendVO", 0);
    NSArray *games = [recommendVO[@"gameList"] isKindOfClass:NSArray.class] ? recommendVO[@"gameList"] : nil;
    if (games.count > 0) {
        NSInteger floatCnt = 0;
        for (id gObj in games) {
            if (![gObj isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *item = (NSDictionary *)gObj;
            NSString *jumpUrl = [item[@"jumpUrl"] isKindOfClass:NSString.class] ? item[@"jumpUrl"] : @"";
            NSString *appId = afExtractUrlParam(jumpUrl, @"appId");
            if (!appId.length) continue;
            NSString *driverId = [NSString stringWithFormat:@"%@", item[@"trafficDriverId"] ?: (item[@"driverId"] ?: @"")];
            if (driverId.length) {
                NSString *moduleId = [NSString stringWithFormat:@"%@", item[@"gameModuleId"] ?: (item[@"moduleId"] ?: @"")];
                floatCnt++;
                double delay = floatCnt * 0.6;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSDictionary *cPayload = @{
                        @"handlerName": @"rpc",
                        @"data": @{
                            @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.channeltask.floatingball.consult",
                            @"showError": @NO,
                            @"showLoading": @NO,
                            @"requestData": @[@{@"sceneId": sceneId, @"taskId": driverId, @"passThrough": @"", @"source": @"zmxy_mc_xctsup08"}],
                            @"getResponse": @YES
                        },
                        @"callbackId": [NSString stringWithFormat:@"rpc_gc_fb_c_%@.%@", ts, [AntForestManager getNumberRandom:12]]
                    };
                    NSData *cd = [NSJSONSerialization dataWithJSONObject:@[cPayload] options:0 error:nil];
                    if (cd) [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:cd encoding:NSUTF8StringEncoding] url:urlHome];
                    
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                        NSDictionary *fPayload = @{
                            @"handlerName": @"rpc",
                            @"data": @{
                                @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.channeltask.floatingball.complete",
                                @"showError": @NO,
                                @"showLoading": @NO,
                                @"requestData": @[@{@"floatingBallTypeList": @[@"CHANNEL_FLOATING_BALL"], @"gameId": appId, @"gameModuleId": moduleId, @"source": @"zmxy_mc_xctsup08", @"trafficDriverId": driverId}],
                                @"getResponse": @YES
                            },
                            @"callbackId": [NSString stringWithFormat:@"rpc_gc_fb_f_%@.%@", ts2, [AntForestManager getNumberRandom:12]]
                        };
                        NSData *fd = [NSJSONSerialization dataWithJSONObject:@[fPayload] options:0 error:nil];
                        if (fd) [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:fd encoding:NSUTF8StringEncoding] url:urlHome];
                    });
                });
                if (floatCnt >= 6) break;
            } else {
                BOOL shouldEnter = NO;
                @synchronized(self) {
                    if (!sGameCenterDoneRecommendApps) sGameCenterDoneRecommendApps = [NSMutableSet set];
                    if (sGameCenterDoneRecommendApps.count < 3 && ![sGameCenterDoneRecommendApps containsObject:appId]) {
                        [sGameCenterDoneRecommendApps addObject:appId];
                        shouldEnter = YES;
                    }
                }
                if (shouldEnter) {
                    [self submitMiniGameEnterEventsForJumpUrl:jumpUrl sceneCode:sceneId bridge:bridge];
                }
            }
        }
        if (floatCnt > 0) {
            [self recordStage:[NSString stringWithFormat:@"绿洲乐园：自动完成 %ld 项推荐游戏频道浮动球任务", (long)floatCnt]];
        }
    }
}

static NSTimeInterval sPvpRewardCheckPendingAt = 0;
static NSTimeInterval sLastPvpRewardClaimAt = 0;

-(void)runBackgroundPvpRewardCheckWithForce:(BOOL)force {
    if (!self.enableAutoRewardTasks || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    static NSTimeInterval sLastPvpCheckTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!force && (now - sLastPvpCheckTime < 600.0)) return;
    if (force && (now - sLastPvpCheckTime < 60.0)) return;
    sLastPvpCheckTime = now;
    sPvpRewardCheckPendingAt = now;
    
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    // 1. 查询 1V1 主页待领奖励状态
    NSString *argPvpHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryPvpHomeInfo\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"queryWaitToReceive\":true,\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_af_silent_pvp_home_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argPvpHome url:urlHome];
    // 2. 补充查询 energyPvpInfo.hasReward（双保险）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PSDJsBridge *b = self.jsBridge;
        if (!b) return;
        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
        NSString *argPvpMisc = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryMiscInfo\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"extInfo\":\"{\\\"checkReward\\\":true}\",\"queryBizType\":\"energyPvpInfo\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_af_silent_pvp_misc_%@.%@\"}]", ts2, [AntForestManager getNumberRandom:12]];
        [self safeFlushBridge:b message:argPvpMisc url:urlHome];
    });
}

-(void)handlePvpRewardResponse:(NSDictionary *)resData {
    if (!self.enableAutoRewardTasks || ![resData isKindOfClass:NSDictionary.class]) return;
    // A. receivePvpRewards 回包：记录领取到的 1V1 奖励
    NSArray *receivedRewards = [resData[@"receivedRewards"] isKindOfClass:NSArray.class] ? resData[@"receivedRewards"] : nil;
    if (receivedRewards.count > 0) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (id obj in receivedRewards) {
            if (![obj isKindOfClass:NSDictionary.class]) continue;
            NSString *rName = [obj[@"rewardName"] isKindOfClass:NSString.class] ? obj[@"rewardName"] : @"奖励";
            NSString *rType = [obj[@"rewardType"] isKindOfClass:NSString.class] ? obj[@"rewardType"] : @"";
            NSInteger energy = [obj[@"energy"] integerValue];
            if ([rType isEqualToString:@"energy"] && energy > 0) {
                [parts addObject:[NSString stringWithFormat:@"%@(%ldg能量)", rName, (long)energy]];
            } else {
                [parts addObject:rName];
            }
        }
        if (parts.count > 0) {
            [self recordStage:[NSString stringWithFormat:@"1V1能量挑战：自动领取每日奖励【%@】", [parts componentsJoinedByString:@"、"]]];
        }
        return;
    }
    
    // B. queryPvpHomeInfo / queryMiscInfo(energyPvpInfo) 回包：检测到 hasReward 或 waitToReceiveRewardCount > 0 时立即领奖
    NSDictionary *curRec = [resData[@"currentEnergyPvpBattleRecord"] isKindOfClass:NSDictionary.class] ? resData[@"currentEnergyPvpBattleRecord"] : nil;
    NSDictionary *prevRec = [resData[@"previousEnergyPvpBattleRecord"] isKindOfClass:NSDictionary.class] ? resData[@"previousEnergyPvpBattleRecord"] : nil;
    NSDictionary *combineMap = [resData[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] ? resData[@"combineHandlerVOMap"] : nil;
    NSDictionary *pvpInfo = [resData[@"energyPvpInfo"] isKindOfClass:NSDictionary.class] ? resData[@"energyPvpInfo"] : ([combineMap[@"energyPvpInfo"] isKindOfClass:NSDictionary.class] ? combineMap[@"energyPvpInfo"] : nil);
    BOOL hasReward = [curRec[@"hasReward"] boolValue] ||
                     [prevRec[@"hasReward"] boolValue] ||
                     [pvpInfo[@"hasReward"] boolValue] ||
                     [resData[@"waitToReceiveRewardCount"] integerValue] > 0 ||
                     [resData[@"waitToReceiveRecordCount"] integerValue] > 0;
    if (!hasReward) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastPvpRewardClaimAt < 15.0) return;
    sLastPvpRewardClaimAt = now;
    PSDJsBridge *bridge = self.jsBridge;
    if (!bridge) return;
    sPvpRewardCheckPendingAt = now;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *argClaim = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.receivePvpRewards\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_af_silent_pvp_claim_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self recordStage:@"1V1能量挑战：检测到待领取奖励，正在后台自动领取..."];
    [self safeFlushBridge:bridge message:argClaim url:urlHome];
}

-(void)queryFarmTaskList {
    [self queryFarmTaskListWithForce:NO];
}

-(void)queryFarmTaskListWithForce:(BOOL)force {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoFarmTasks) return;
    PSDJsBridge *bridge = self.farmBridge ?: self.jsBridge;
    if (!bridge) return;
    initDailyTaskCache();
    
    static NSTimeInterval lastQueryFarmTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval minInterval = force ? 1.0 : 6.0;
    if (now - lastQueryFarmTime < minInterval) return;
    lastQueryFarmTime = now;
    
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *urlDynamic = [self effectiveUrlForBridge:bridge];
    NSString *urlFarm = urlDynamic ?: [self effectiveUrlForSceneCode:@"ANTFARM_ORCHARD_TASK_V2"];
    
    NSLog(@"[AntForestPort] 芭芭农场：正在拉取最新肥料任务（orchardListTask + 抽抽乐 + 签到/礼包）...");
    
    // 1. 芭芭农场真正的主任务列表（com.alipay.antfarm.orchardListTask，支持森林首页后台直接拉取）
    NSString *argOrchardList = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.orchardListTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"plantHiddenMMC\":\"false\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argOrchardList url:urlFarm];
    
    // 2. 芭芭农场抽抽乐任务列表（com.alipay.antieptask.listTaskantorchard / ANTORCHARD_DRAW_TIMES_TASK）
    NSString *argOrchardDraw = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskantorchard\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"extend\":{\"appMode\":\"normal\"},\"requestType\":\"RPC\",\"sceneCode\":\"ANTORCHARD_DRAW_TIMES_TASK\",\"source\":\"antorchard\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argOrchardDraw url:urlFarm];
    
    // 3. 兼容旧版 OpenGreen 农场任务列表 (ANTFARM_ORCHARD_TASK_V2)
    NSString *argFarm1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.listTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFARM_ORCHARD_TASK_V2\",\"source\":\"BABA_FARM\",\"requestType\":\"RPC\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, randNum];
    [self safeFlushBridge:bridge message:argFarm1 url:urlFarm];
    
    // 4. 芭芭农场增强：每日签到、七日礼包、肥料袋、回访奖励、砸金蛋、农场乐园任务（10 分钟节流防重复）
    static NSTimeInterval sLastFarmExtrasTime = 0;
    if (now - sLastFarmExtrasTime >= 600.0) {
        sLastFarmExtrasTime = now;
        NSString *argSign = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.orchardSign\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"signScene\":\"ANTFARM_ORCHARD_SIGN_V2\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argSign url:urlFarm];
        
        NSString *argLottery = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antorchard.drawLottery\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"lotteryScene\":\"receiveLotteryPlus\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argLottery url:urlFarm];
        
        NSString *argPacket = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antorchard.extraInfoSet\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizCode\":\"fertilizerPacket\",\"bizParam\":{\"action\":\"queryCollectFertilizerPacket\"},\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argPacket url:urlFarm];
        
        NSString *argVisitAward = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antorchard.receiveOrchardVisitAward\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argVisitAward url:urlFarm];
        
        NSString *argEgg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antorchard.smashedGoldenEgg\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"seneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argEgg url:urlFarm];
        
        NSString *argOrchardPlay = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.charitygamecenter.queryOptionalPlay\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizType\":\"ANTORCHARD\",\"commonDegradeFilterRequest\":{\"appMode\":\"normal\",\"deviceLevel\":\"high\",\"initialized\":true,\"platform\":\"Ios\",\"unityDeviceLevel\":\"high\"},\"playTypeList\":[\"TASK_TRIGGER\"],\"recentAppRecordList\":[],\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"H5\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argOrchardPlay url:urlFarm];
    }
    
    // 同时触发 Web 页面自动化呼出“领肥料”面板并领奖
    [self openFarmTaskPanelOnWebView];
    [self claimAllVisibleFarmRewardsOnWebView];
}

-(void)signVitalityTask:(NSString *)signId {
    [self signVitalityTask:signId sceneCode:@"ANTFOREST_ENERGY_TASK_SIGN"];
}

-(void)signVitalityTask:(NSString *)signId sceneCode:(NSString *)sceneCode {
    [self probeAndRestoreBridges];
    if (!self.rewardTaskBridge && self.jsBridge) {
        self.rewardTaskBridge = self.jsBridge;
    }
    PSDJsBridge *forestHomeBridge = self.jsBridge ?: self.rewardTaskBridge;
    PSDJsBridge *bridge = self.rewardTaskBridge ?: self.jsBridge ?: self.oceanBridge ?: self.aiFishBridge ?: self.farmBridge ?: self.monopolyBridge ?: self.lotteryBridge;
    if (!forestHomeBridge && !bridge) return;
    
    self.lastRpcOperationType = @"com.alipay.antiep.sign";
    
    NSString *effectiveUid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    
    NSString *forestUrl = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    NSString *bridgeUrl = [self effectiveUrlForBridge:forestHomeBridge ?: bridge];
    if (bridgeUrl.length && ([bridgeUrl containsString:@"180020010001247580"] || [bridgeUrl containsString:@"60000002"] || [bridgeUrl containsString:@"home.html"])) {
        forestUrl = bridgeUrl;
    }
    
    // 严格保留服务端的原生 sceneCode（如 ANTFOREST_ENERGY_TASK_SIGN），若为空则默认 ANTFOREST_ENERGY_TASK_SIGN
    // 严禁篡改为 ANTFOREST_ENERGY_SIGN，否则服务端报 1400000004 签到实例不存在！
    NSString *scene = sceneCode.length ? sceneCode : @"ANTFOREST_ENERGY_TASK_SIGN";
    NSString *effectiveSignId = signId.length ? signId : @"";
    
    // 1. 标准 antiep.sign RPC（能量任务签到实体）
    // 即使 effectiveSignId 暂时为空，也立即发送基础签到 RPC，确保服务端能触发默认签到或返回实例
    NSMutableDictionary *reqDict = [NSMutableDictionary dictionaryWithDictionary:@{
        @"source": @"ANTFOREST",
        @"sceneCode": scene,
        @"requestType": @"rpc",
        @"userId": effectiveUid ?: @""
    }];
    if (effectiveSignId.length) {
        reqDict[@"entityId"] = effectiveSignId;
    }
    NSData *reqJson = [NSJSONSerialization dataWithJSONObject:@[reqDict] options:0 error:nil];
    NSString *reqStr = reqJson ? [[NSString alloc] initWithData:reqJson encoding:NSUTF8StringEncoding] : @"";
    if (reqStr.length) {
        NSString *arg1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.sign\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":%@,\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", reqStr, timeStamp, randNum];
        [forestHomeBridge _doFlushMessageQueue:arg1 url:forestUrl];
        if (bridge && bridge != forestHomeBridge) {
            [bridge _doFlushMessageQueue:arg1 url:forestUrl];
        }
    }
    
    // 2. 连续签到与通用签到 RPC（sceneCode: ANTFOREST_LIANXU_SIGN_2025）
    NSString *argLianxu = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.sign\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"source\":\"ANTFOREST\",\"sceneCode\":\"ANTFOREST_LIANXU_SIGN_2025\",\"requestType\":\"rpc\",\"userId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@_lx\"}]", effectiveUid ?: @"", timeStamp, randNum];
    [forestHomeBridge _doFlushMessageQueue:argLianxu url:forestUrl];
    if (bridge && bridge != forestHomeBridge) {
        [bridge _doFlushMessageQueue:argLianxu url:forestUrl];
    }
    
    // 3. 若无 signId，同步发送 queryCommonSign 获取最新签到实体
    if (!effectiveSignId.length) {
        NSString *queryCs = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.queryCommonSign\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizType\":\"%@\",\"withEntity\":true}],\"appName\":\"antforest\",\"getResponse\":true},\"callbackId\":\"rpc_%@.%@_qcs\"}]", scene, timeStamp, [AntForestManager getNumberRandom:15]];
        [forestHomeBridge _doFlushMessageQueue:queryCs url:forestUrl];
        if (bridge && bridge != forestHomeBridge) {
            [bridge _doFlushMessageQueue:queryCs url:forestUrl];
        }
    }
    
    // 4. 端内 JSBridge 双发保障（直接通过页面上下文调用）
    NSString *jsSign = [NSString stringWithFormat:@"(()=>{try{"
                        "if(window.AlipayJSBridge&&window.AlipayJSBridge.call){"
                        "  var uid = '%@';"
                        "  var eid = '%@';"
                        "  var sc = '%@';"
                        "  var req = [{source:'ANTFOREST',sceneCode:sc,requestType:'rpc',userId:uid}];"
                        "  if(eid.length) req[0].entityId = eid;"
                        "  window.AlipayJSBridge.call('rpc',{"
                        "    operationType:'com.alipay.antiep.sign',"
                        "    requestData:req,"
                        "    headers:{'source':'chInfo_ch_appcenter__chsub_9patch','ags-source':'chInfo_ch_appcenter__chsub_9patch'},"
                        "    getResponse:true"
                        "  },function(res){"
                        "    console.log('[AntForestPort] AlipayJSBridge sign returned:',res);"
                        "  });"
                        "  window.AlipayJSBridge.call('rpc',{"
                        "    operationType:'com.alipay.antiep.sign',"
                        "    requestData:[{source:'ANTFOREST',sceneCode:'ANTFOREST_LIANXU_SIGN_2025',requestType:'rpc',userId:uid}],"
                        "    headers:{'source':'chInfo_ch_appcenter__chsub_9patch','ags-source':'chInfo_ch_appcenter__chsub_9patch'},"
                        "    getResponse:true"
                        "  },function(res){"
                        "    console.log('[AntForestPort] AlipayJSBridge lianxu sign returned:',res);"
                        "  });"
                        "}"
                        "}catch(e){}})();", effectiveUid ?: @"", effectiveSignId, scene];
    [self executeRewardTaskScriptOnWebView:jsSign];
}

-(void)applyVitalityTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title {
    NSString *scene = sceneCode.length ? sceneCode : @"ANTFOREST_VITALITY_TASK";
    BOOL isFarmScene = [scene containsString:@"FARM"] || [scene containsString:@"ORCHARD"] || [scene isEqualToString:@"10021"] || [scene isEqualToString:@"3646"] || [scene hasPrefix:@"BABA_"];
    BOOL isMonopolyScene = [scene containsString:@"MONOPOLY"] || [scene containsString:@"HSDWY"];
    BOOL isLotteryScene = [scene containsString:@"DRAW"] || [scene containsString:@"LOTTERY"];
    BOOL isRescueScene = [scene containsString:@"RESCUE"];
    BOOL isOceanScene = [scene containsString:@"OCEAN"] || isRescueScene;
    BOOL isAIFishScene = [scene containsString:@"AIFISH"] && !isRescueScene;
    BOOL isDodoScene = [scene containsString:@"ANTDODO"] || [scene containsString:@"DODO"];
    BOOL isOpenGreenScene = isFarmScene || isLotteryScene || isMonopolyScene || isOceanScene || isAIFishScene || isDodoScene;
    PSDJsBridge *bridge = nil;
    if (isAIFishScene) {
        bridge = self.aiFishBridge ?: self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isDodoScene) {
        bridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isOceanScene) {
        bridge = self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isFarmScene) {
        bridge = self.farmBridge ?: self.jsBridge;
    } else if (isMonopolyScene) {
        bridge = self.monopolyBridge ?: self.jsBridge;
    } else if (isLotteryScene) {
        bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else {
        bridge = self.rewardTaskBridge ?: self.jsBridge;
    }
    if (!taskType.length || !bridge) return;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = [self urlForSceneCode:scene bridge:bridge];
    NSString *source = isDodoScene ? @"ANTDODO" : ((isRescueScene || isAIFishScene) ? @"ANT_OCEAN" : (isOceanScene ? @"ANT_FOREST" : (isFarmScene ? @"BABA_FARM" : @"ANTFOREST")));
    
    // 寻宝、保护地、神奇海洋、AI摸鱼与芭芭农场专属 OpenGreen 任务网关申请，以及导流/淘宝类任务
    BOOL isDaoliuTask = [taskType.lowercaseString containsString:@"daoliu"] ||
                        [taskType.lowercaseString containsString:@"taobao"] ||
                        [taskType.lowercaseString containsString:@"tb_"] ||
                        [taskType.lowercaseString containsString:@"kuaishou"] ||
                        [taskType.lowercaseString containsString:@"ks_"] ||
                        [taskType.lowercaseString containsString:@"xianyu"] ||
                        [taskType.lowercaseString containsString:@"uc"] ||
                        [title containsString:@"淘宝"] ||
                        [title containsString:@"逛"] ||
                        [title containsString:@"搜"];
    if (isOpenGreenScene || isDaoliuTask) {
        if (isFarmScene) {
            // 芭芭农场全场景任务在服务端不支持 applyTask（调用必报 3000 系统出错），直接跳过申请
            return;
        }
        NSString *argOg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.applyTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, randNum];
        [self safeFlushBridge:bridge message:argOg url:url];
        return;
    }
    
    // 1. 标准 antiep.applyTask
    NSString *arg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.applyTask\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, randNum];
    [self safeFlushBridge:bridge message:arg url:url];
    
    // 2. OpenGreen 任务网关同步申请
    if ([scene containsString:@"VITALITY"] || [scene containsString:@"FOREST"]) {
        NSString *argOg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.applyTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argOg url:url];
    }
}

-(void)applyVitalityTask:(NSString *)taskType sceneCode:(NSString *)sceneCode {
    [self applyVitalityTask:taskType sceneCode:sceneCode taskTitle:@""];
}

-(void)applyOceanTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title {
    [self applyVitalityTask:taskType sceneCode:sceneCode.length ? sceneCode : @"ANTOCEAN_TASK" taskTitle:title];
}

-(void)exchangeVitalityTaskAsset:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title caQuotaId:(NSString *)caQuotaId {
    PSDJsBridge *bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    if (!taskType.length || !bridge) return;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)[[NSDate date] timeIntervalSince1970] * 1000];
    NSString *taskScene = sceneCode.length ? sceneCode : @"ANTFOREST_NORMAL_DRAW_TASK";
    BOOL isActivityDraw = [taskScene containsString:@"ACTIVITY"];
    NSString *drawScene = isActivityDraw ? @"ANTFOREST_ACTIVITY_DRAW" : @"ANTFOREST_NORMAL_DRAW";
    NSString *actId = isActivityDraw ? (sActivityDrawActivityId ?: @"") : (sNormalDrawActivityId ?: @"");
    NSString *url = [self urlForSceneCode:taskScene bridge:bridge];
    
    // 森林寻宝活力值兑换机会真实接口：com.alipay.antiepdrawprod.exchangeTimesFromTaskopengreen
    NSString *argExchange = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiepdrawprod.exchangeTimesFromTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"activityId\":\"%@\",\"requestType\":\"RPC\",\"sceneCode\":\"%@\",\"source\":\"task_entry\",\"taskSceneCode\":\"%@\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", actId, drawScene, taskScene, taskType, timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argExchange url:url];
}

-(void)submitMiniGameEnterEventsForJumpUrl:(NSString *)jumpUrl bridge:(PSDJsBridge *)bridge {
    [self submitMiniGameEnterEventsForJumpUrl:jumpUrl sceneCode:@"ANTFOREST" bridge:bridge];
}

-(void)submitMiniGameEnterEventsForJumpUrl:(NSString *)jumpUrl sceneCode:(NSString *)sceneCode bridge:(PSDJsBridge *)bridge {
    if (!jumpUrl.length || !bridge) return;
    NSString *gameAppId = afExtractUrlParam(jumpUrl, @"appId");
    if (!gameAppId.length || (![gameAppId hasPrefix:@"2021"] && ![gameAppId hasPrefix:@"206017"])) return;
    
    NSString *chInfo = afExtractUrlParam(jumpUrl, @"chInfo");
    if (!chInfo.length || [chInfo containsString:@"\""]) chInfo = @"zfbhy_mc_wkenoz66";
    NSString *channel = afExtractUrlParam(jumpUrl, @"channel");
    if (!channel.length) channel = afExtractUrlParam(jumpUrl, @"gameChannel");
    NSString *sceneId = afExtractUrlParam(jumpUrl, @"scene");
    if (!sceneId.length) sceneId = sceneCode.length ? sceneCode : @"ANTFOREST";
    NSString *taskId = afExtractUrlParam(jumpUrl, @"taskId");
    NSString *subScene = afExtractUrlParam(jumpUrl, @"subScene");
    NSString *passThrough = afExtractUrlParam(jumpUrl, @"channelTaskPassThrough");
    NSString *originalMapStr = afExtractUrlParam(jumpUrl, @"originalMap");
    if (originalMapStr.length && (!taskId.length || !subScene.length)) {
        NSData *omData = [originalMapStr dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *om = omData ? [NSJSONSerialization JSONObjectWithData:omData options:0 error:nil] : nil;
        if ([om isKindOfClass:NSDictionary.class]) {
            if (!taskId.length && [om[@"taskId"] isKindOfClass:NSString.class]) taskId = om[@"taskId"];
            if (!subScene.length && [om[@"subScene"] isKindOfClass:NSString.class]) subScene = om[@"subScene"];
        }
    }
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    
    // 0. 对齐 Sesame-GR TaskAlternative.completeByLink：前置 queryGameComponent(START_APP_FIRST_REQ)
    NSMutableDictionary *compReq = [NSMutableDictionary dictionaryWithDictionary:@{
        @"appId": gameAppId,
        @"chInfo": chInfo,
        @"reqType": @"START_APP_FIRST_REQ",
        @"scene": sceneId,
        @"sourceTab": @"buoy",
        @"closeAd": @NO,
        @"deviceLevel": @"high",
        @"notUnityDeviceLevel": @"high",
        @"unityDeviceLevel": @"high",
        @"virtualActivity": @NO,
        @"setHead": @NO,
        @"dayAdViewCnt": @0,
        @"monthAdViewCnt": @0,
        @"closeCntMap": @{},
        @"panelLaunchableCheckMap": @{
            @"SET_HEAD_TASK": @YES,
            @"SUBSCRIBE_TASK": @YES,
            @"THIRD_PARTY_GAME_ADD_DESKTOP": @YES
        }
    }];
    if (channel.length) compReq[@"channel"] = channel;
    if (taskId.length) compReq[@"taskId"] = taskId;
    if (subScene.length) compReq[@"subScene"] = subScene;
    if (passThrough.length) compReq[@"channelTaskPassThrough"] = passThrough;
    NSDictionary *compPayload = @{
        @"handlerName": @"rpc",
        @"data": @{
            @"operationType": @"com.alipay.gamecenteruprod.biz.rpc.queryGameComponent",
            @"showError": @NO,
            @"showLoading": @NO,
            @"requestData": @[compReq],
            @"getResponse": @YES
        },
        @"callbackId": [NSString stringWithFormat:@"rpc_gc_comp_%@.%@", timeStamp, [AntForestManager getNumberRandom:12]]
    };
    NSData *compData = [NSJSONSerialization dataWithJSONObject:@[compPayload] options:0 error:nil];
    if (compData) {
        [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:compData encoding:NSUTF8StringEncoding] url:urlHome];
    }
    
    // 1. 游戏中心无 UI 进游戏事件上报 (enterGame, paladinxVersion=2.19.50) + 首帧事件 (GAME_FIRST_FRAME) + 游玩时长
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
        NSString *argEnter = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.gamecenteruprod.biz.rpc.v3.submitUserAction\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"gameFramework\",\"actionCode\":\"enterGame\",\"gameId\":\"%@\",\"paladinxVersion\":\"2.19.50\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", gameAppId, ts2, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argEnter url:urlHome];
        
        NSString *idempotentNo = [NSString stringWithFormat:@"platform_%@_%@_0", ts2, [AntForestManager getNumberRandom:5]];
        NSDictionary *evPayload = @{
            @"handlerName": @"rpc",
            @"data": @{
                @"operationType": @"com.alipay.gameevent.biz.rpc.submitEvent",
                @"showError": @NO,
                @"showLoading": @NO,
                @"requestData": @[@{
                    @"appId": gameAppId,
                    @"eventId": @"GAME_FIRST_FRAME",
                    @"idempotentNo": idempotentNo,
                    @"source": @"paladinx_auto",
                    @"eventAttrMap": @{
                        @"ALIVE_ENTER": @"0",
                        @"CH_INFO": chInfo,
                        @"CPS_ID": @"unknown",
                        @"PALADINX_VERSION": @"2.19.50",
                        @"PLAY_SCENE": @"NORMAL",
                        @"SCENE_ID": sceneId
                    }
                }],
                @"getResponse": @YES
            },
            @"callbackId": [NSString stringWithFormat:@"rpc_gc_ff_%@.%@", ts2, [AntForestManager getNumberRandom:12]]
        };
        NSData *evData = [NSJSONSerialization dataWithJSONObject:@[evPayload] options:0 error:nil];
        if (evData) {
            [self safeFlushBridge:bridge message:[[NSString alloc] initWithData:evData encoding:NSUTF8StringEncoding] url:urlHome];
        }
        
        NSString *argDuration = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.gamecenteruprod.biz.rpc.v3.submitUserPlayDurationAction\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"gameAppId\":\"%@\",\"playTime\":32,\"source\":\"antorchard\",\"statisticTag\":\"\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", gameAppId, ts2, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argDuration url:urlHome];
    });
}

-(void)submitThirdPartyJumpMtopForJumpUrl:(NSString *)jumpUrl sceneCode:(NSString *)sceneCode taskType:(NSString *)taskType bridge:(PSDJsBridge *)bridge {
    if (!jumpUrl.length || !sceneCode.length || !taskType.length || !bridge) return;
    // 兼容二次 URL 编码的嵌套跳转参数（如去灵光、去淘宝签到、去神奇鱼塘等 CALL_APP_OUT_TASK）
    NSString *decoded = jumpUrl;
    for (int i = 0; i < 2; i++) {
        NSString *next = [decoded stringByRemovingPercentEncoding];
        if (!next.length || [next isEqualToString:decoded]) break;
        decoded = next;
    }
    static NSRegularExpression *tokenRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tokenRegex = [NSRegularExpression regularExpressionWithPattern:@"(?:[?&]|%3F|%26)(?:userToken|user_token|tToken|token)=([^&#%\\s]+)" options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSTextCheckingResult *tm = [tokenRegex firstMatchInString:decoded options:0 range:NSMakeRange(0, decoded.length)];
    if (!tm || tm.numberOfRanges < 2) return;
    NSString *userToken = [decoded substringWithRange:[tm rangeAtIndex:1]];
    if (!userToken.length || [userToken containsString:@"${"] || [userToken containsString:@"\""]) return;
    
    NSDictionary *bizParamDict = @{
        @"source": @"taobao",
        @"token": userToken,
        @"taskType": taskType,
        @"sceneCode": sceneCode
    };
    NSData *bpData = [NSJSONSerialization dataWithJSONObject:bizParamDict options:0 error:nil];
    if (!bpData) return;
    NSString *bizParamStr = [[NSString alloc] initWithData:bpData encoding:NSUTF8StringEncoding];
    
    NSDictionary *mtopData = @{
        @"bizType": @"achievement.antFinishTask",
        @"bizParam": bizParamStr,
        @"ttid": @"1588718881807@taobao_android_10.68.10"
    };
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)[[NSDate date] timeIntervalSince1970] * 1000];
    NSDictionary *payload = @{
        @"handlerName": @"mtop",
        @"data": @{
            @"apiName": @"mtop.aplatform.taobaolife.get",
            @"apiVersion": @"1.0",
            @"data": mtopData,
            @"type": @"GET",
            @"dataType": @"json",
            @"ecode": @0,
            @"needLogin": @NO,
            @"usePost": @NO,
            @"timeout": @15000,
            @"headers": @{
                @"referer": @"https://pages-fast.m.taobao.com/wow/z/tblife/achievement-i/JX4ezmspfN8txPMWyawe"
            }
        },
        @"callbackId": [NSString stringWithFormat:@"mtop_%@.%@", timeStamp, [AntForestManager getNumberRandom:15]]
    };
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
    if (!jsonData) return;
    NSString *argMtop = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    NSString *urlHome = [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    [self safeFlushBridge:bridge message:argMtop url:urlHome];
}

-(void)finishVitalityTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title {
    NSString *scene = sceneCode.length ? sceneCode : @"ANTFOREST_VITALITY_TASK";
    BOOL isManorScene = [scene containsString:@"ANTFARM_FOOD"] || [scene containsString:@"MANOR"];
    BOOL isFarmScene = !isManorScene && ([scene containsString:@"FARM"] || [scene containsString:@"ORCHARD"] || [scene isEqualToString:@"10021"] || [scene isEqualToString:@"3646"] || [scene hasPrefix:@"BABA_"]);
    BOOL isMonopolyScene = [scene containsString:@"MONOPOLY"] || [scene containsString:@"HSDWY"];
    BOOL isLotteryScene = [scene containsString:@"DRAW"] || [scene containsString:@"LOTTERY"];
    BOOL isRescueScene = [scene containsString:@"RESCUE"];
    BOOL isOceanScene = [scene containsString:@"OCEAN"] || isRescueScene;
    BOOL isAIFishScene = [scene containsString:@"AIFISH"] && !isRescueScene;
    BOOL isDodoScene = [scene containsString:@"ANTDODO"] || [scene containsString:@"DODO"];
    BOOL isOpenGreenScene = isLotteryScene || isMonopolyScene || isOceanScene || isAIFishScene || isDodoScene;
    PSDJsBridge *bridge = nil;
    if (isManorScene) {
        bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    } else if (isAIFishScene) {
        bridge = self.aiFishBridge ?: self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isDodoScene) {
        bridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isOceanScene) {
        bridge = self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isFarmScene) {
        bridge = self.farmBridge ?: self.jsBridge;
    } else if (isMonopolyScene) {
        bridge = self.monopolyBridge ?: self.jsBridge;
    } else if (isLotteryScene) {
        bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else {
        bridge = self.rewardTaskBridge ?: self.jsBridge;
    }
    if (!taskType.length || !bridge) return;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *outBizNo = [NSString stringWithFormat:@"%@_%@_%@", taskType, timeStamp, [AntForestManager getNumberRandom:6]];
    NSString *url = [self urlForSceneCode:scene bridge:bridge];
    NSString *source = isManorScene ? @"antfarm" : (isDodoScene ? @"ANTDODO" : ((isRescueScene || isAIFishScene) ? @"ANT_OCEAN" : (isOceanScene ? @"ANT_FOREST" : (isFarmScene ? @"BABA_FARM" : @"ANTFOREST"))));
    
    // 芭芭农场专属完成通道（完全对齐 Sesame-GR AntOrchardRpcCall）：
    // - ANTORCHARD_DRAW_TIMES_TASK 抽抽乐任务 -> com.alipay.antieptask.finishTaskantorchard
    // - orchardListTask 常规肥料任务 -> com.alipay.antiep.finishTask (requestType=NORMAL, source=ANTFARM_ORCHARD, userId, version=20250812.01)
    if (isFarmScene) {
        if ([scene containsString:@"ANTORCHARD_DRAW"]) {
            NSString *argOrchardDrawFinish = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.finishTaskantorchard\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"outBizNo\":\"%@\",\"sceneCode\":\"%@\",\"source\":\"antorchard\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", outBizNo, scene, taskType, timeStamp, randNum];
            [self safeFlushBridge:bridge message:argOrchardDrawFinish url:url];
        } else {
            NSString *effectiveUid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
            NSString *farmOutBiz = [NSString stringWithFormat:@"%@%@", effectiveUid, timeStamp];
            NSString *argOrchardFinish = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.finishTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"outBizNo\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"%@\",\"source\":\"ANTFARM_ORCHARD\",\"taskType\":\"%@\",\"userId\":\"%@\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", farmOutBiz, scene, taskType, effectiveUid, timeStamp, randNum];
            [self safeFlushBridge:bridge message:argOrchardFinish url:url];
        }
        return;
    }
    
    // 寻宝、保护地、神奇海洋、AI摸鱼专属 OpenGreen 任务网关完成，以及淘宝、导流、外链类任务，仅派发 OpenGreen，避免向不支持的旧版 antiep 发送导致 3000 / 400000040 报错
    BOOL isDaoliuTask = [taskType.lowercaseString containsString:@"daoliu"] ||
                        [taskType.lowercaseString containsString:@"taobao"] ||
                        [taskType.lowercaseString containsString:@"tb_"] ||
                        [taskType.lowercaseString containsString:@"kuaishou"] ||
                        [taskType.lowercaseString containsString:@"ks_"] ||
                        [taskType.lowercaseString containsString:@"xianyu"] ||
                        [taskType.lowercaseString containsString:@"uc"] ||
                        [title containsString:@"淘宝"] ||
                        [title containsString:@"逛"] ||
                        [title containsString:@"搜"];
    if (isOpenGreenScene || isDaoliuTask) {
        // 对齐 Sesame-GR AntForestRpcCall.finishMonopolyTask：新版保护地任务必须使用 requestType="H5"，避免服务端以不支持 RPC（400000040）驳回
        NSString *ogRequestType = isMonopolyScene ? @"H5" : @"RPC";
        NSString *argOpenGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.finishTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"outBizNo\":\"%@_og\",\"requestType\":\"%@\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, outBizNo, ogRequestType, source, timeStamp, randNum];
        [self safeFlushBridge:bridge message:argOpenGreen url:url];
        if (isLotteryScene && ([taskType containsString:@"XLIGHT"] || [taskType containsString:@"AD_"])) {
            NSString *argAd = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.finishTask\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"outBizNo\":\"%@_ad\",\"requestType\":\"RPC\",\"sceneCode\":\"%@\",\"source\":\"ADBASICLIB\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", outBizNo, scene, taskType, timeStamp, [AntForestManager getNumberRandom:15]];
            [self safeFlushBridge:bridge message:argAd url:url];
        }
        return;
    }
    
    // 1. 标准 antiep.finishTask
    NSString *argGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.finishTask\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"outBizNo\":\"%@\",\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, outBizNo, source, timeStamp, randNum];
    [self safeFlushBridge:bridge message:argGreen url:url];
    
    // 2. 农场非主场景（如 10021、BABA_FARM_TASK）同时补充主场景 ANTFARM_ORCHARD_TASK_V2 双向确认
    if (isFarmScene && ![scene isEqualToString:@"ANTFARM_ORCHARD_TASK_V2"] && ![scene isEqualToString:@"ORCHARD_LIMITED_TIME_CHALLENGE"]) {
        NSString *argGreenV2 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.finishTask\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFARM_ORCHARD_TASK_V2\",\"taskType\":\"%@\",\"outBizNo\":\"%@_v2\",\"requestType\":\"RPC\",\"source\":\"BABA_FARM\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", taskType, outBizNo, timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argGreenV2 url:url];
    }
    
    // 3. 补充 antieptask.finishTaskopengreen 兼容 OpenGreen 任务网关（全场景支持）
    NSString *argOpenGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.finishTaskopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"outBizNo\":\"%@_og\",\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, outBizNo, source, timeStamp, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:argOpenGreen url:url];
}

-(void)receiveVitalityTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName {
    NSString *scene = sceneCode.length ? sceneCode : @"ANTFOREST_VITALITY_TASK";
    BOOL isManorScene = [scene containsString:@"ANTFARM_FOOD"] || [scene containsString:@"MANOR"];
    BOOL isFarmScene = !isManorScene && ([scene containsString:@"FARM"] || [scene containsString:@"ORCHARD"] || [scene isEqualToString:@"10021"] || [scene isEqualToString:@"3646"] || [scene hasPrefix:@"BABA_"]);
    BOOL isMonopolyScene = [scene containsString:@"MONOPOLY"] || [scene containsString:@"HSDWY"];
    BOOL isLotteryScene = [scene containsString:@"DRAW"] || [scene containsString:@"LOTTERY"];
    BOOL isRescueScene = [scene containsString:@"RESCUE"];
    BOOL isOceanScene = [scene containsString:@"OCEAN"] || isRescueScene;
    BOOL isAIFishScene = [scene containsString:@"AIFISH"] && !isRescueScene;
    BOOL isDodoScene = [scene containsString:@"ANTDODO"] || [scene containsString:@"DODO"];
    BOOL isOpenGreenScene = isLotteryScene || isMonopolyScene || isOceanScene || isAIFishScene || isDodoScene;
    PSDJsBridge *bridge = nil;
    if (isManorScene) {
        bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    } else if (isAIFishScene) {
        bridge = self.aiFishBridge ?: self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isDodoScene) {
        bridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isOceanScene) {
        bridge = self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else if (isFarmScene) {
        bridge = self.farmBridge ?: self.jsBridge;
    } else if (isMonopolyScene) {
        bridge = self.monopolyBridge ?: self.jsBridge;
    } else if (isLotteryScene) {
        bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
    } else {
        bridge = self.rewardTaskBridge ?: self.jsBridge;
    }
    if (!taskType.length || !bridge) return;
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = [self urlForSceneCode:scene bridge:bridge];
    NSString *source = isManorScene ? @"antfarm" : (isDodoScene ? @"ANTDODO" : ((isRescueScene || isAIFishScene) ? @"ANT_OCEAN" : (isOceanScene ? @"ANT_FOREST" : (isFarmScene ? @"BABA_FARM" : @"ANTFOREST"))));
    
    NSString *pureTaskType = taskType;
    if ([taskType containsString:@"#"]) {
        NSArray *parts = [taskType componentsSeparatedByString:@"#"];
        if (parts.count > 1 && [parts.lastObject length] > 0) {
            pureTaskType = parts.lastObject;
        }
    }
    
    // 芭芭农场专属领奖通道（对齐 Sesame-GR AntOrchardRpcCall）：
    // - ANTORCHARD_DRAW_TIMES_TASK -> com.alipay.antieptask.receiveTaskAwardantorchard
    // - 常规农场任务 -> com.alipay.antiep.receiveTaskAward (requestType=NORMAL, source=ch_appcenter__chsub_9patch, version=20250812.01)
    if (isFarmScene) {
        if ([scene containsString:@"ANTORCHARD_DRAW"]) {
            NSString *argOrchardDrawAward = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardantorchard\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"ignoreLimit\":true,\"requestType\":\"RPC\",\"sceneCode\":\"%@\",\"source\":\"antorchard\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, pureTaskType, timeStamp, randNum];
            [self safeFlushBridge:bridge message:argOrchardDrawAward url:url];
        } else {
            NSString *argOrchardAward = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.receiveTaskAward\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"ignoreLimit\":false,\"requestType\":\"NORMAL\",\"sceneCode\":\"%@\",\"source\":\"ch_appcenter__chsub_9patch\",\"taskType\":\"%@\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, pureTaskType, timeStamp, randNum];
            [self safeFlushBridge:bridge message:argOrchardAward url:url];
        }
        return;
    }
    
    // 寻宝、保护地、神奇海洋、AI摸鱼专属 OpenGreen 任务网关领奖，以及淘宝、导流、外链类任务（仅派发 OpenGreen，避免向不支持的旧版 antiep 发送导致 400000040 报错）
    BOOL isDaoliuTask = [taskType.lowercaseString containsString:@"daoliu"] ||
                        [taskType.lowercaseString containsString:@"taobao"] ||
                        [taskType.lowercaseString containsString:@"tb_"] ||
                        [taskType.lowercaseString containsString:@"kuaishou"] ||
                        [taskType.lowercaseString containsString:@"ks_"] ||
                        [taskType.lowercaseString containsString:@"xianyu"] ||
                        [taskType.lowercaseString containsString:@"uc"] ||
                        [title containsString:@"淘宝"] ||
                        [title containsString:@"逛"] ||
                        [title containsString:@"搜"];
    if (isOpenGreenScene || isDaoliuTask) {
        NSString *argOpenGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, randNum];
        [self safeFlushBridge:bridge message:argOpenGreen url:url];
        if (![pureTaskType isEqualToString:taskType]) {
            NSString *argOpenPure = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, pureTaskType, source, timeStamp, [AntForestManager getNumberRandom:15]];
            [self safeFlushBridge:bridge message:argOpenPure url:url];
        }
        return;
    }
    
    // 1. 标准 antiep.receiveTaskAward
    NSString *argGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.receiveTaskAward\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, randNum];
    [bridge _doFlushMessageQueue:argGreen url:url];
    if ([scene containsString:@"LEYUAN"] || [scene containsString:@"GAME"] || [scene containsString:@"COMMON"]) {
        NSString *argLeyuanOpenGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"ignoreLimit\":true,\"requestType\":\"RPC\",\"sceneCode\":\"%@\",\"source\":\"ch_appcenter__chsub_9patch\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, timeStamp, [AntForestManager getNumberRandom:15]];
        [self safeFlushBridge:bridge message:argLeyuanOpenGreen url:url];
    }
    if (![pureTaskType isEqualToString:taskType]) {
        NSString *argPure = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.receiveTaskAward\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, pureTaskType, source, timeStamp, [AntForestManager getNumberRandom:15]];
        [bridge _doFlushMessageQueue:argPure url:url];
    }
    
    // 2. 农场非主场景同时发送主场景领奖确认
    if (isFarmScene && ![scene isEqualToString:@"ANTFARM_ORCHARD_TASK_V2"]) {
        NSString *argGreenV2 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.receiveTaskAward\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"ANTFARM_ORCHARD_TASK_V2\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"BABA_FARM\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", taskType, timeStamp, [AntForestManager getNumberRandom:15]];
        [bridge _doFlushMessageQueue:argGreenV2 url:url];
    }
    
    // 3. 补充 antieptask.receiveTaskAwardopengreen（全场景支持）
    NSString *argOpenGreen = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, taskType, source, timeStamp, [AntForestManager getNumberRandom:15]];
    [bridge _doFlushMessageQueue:argOpenGreen url:url];
    if (![pureTaskType isEqualToString:taskType]) {
        NSString *argOpenPure = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antieptask.receiveTaskAwardopengreen\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"sceneCode\":\"%@\",\"taskType\":\"%@\",\"ignoreLimit\":false,\"requestType\":\"RPC\",\"source\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", scene, pureTaskType, source, timeStamp, [AntForestManager getNumberRandom:15]];
        [bridge _doFlushMessageQueue:argOpenPure url:url];
    }
}

-(void)receiveOceanTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName {
    [self receiveVitalityTaskAward:taskType sceneCode:sceneCode.length ? sceneCode : @"ANTOCEAN_TASK" taskTitle:title awardName:awardName];
}

-(void)claimVitalityStageAwardsIfNeeded {
    // 阶段累计奖励已在 handleVitalityTaskListResponse 中由服务端数据驱动精准加入队列并领取
    // 彻底停用无差别全量盲发 34 笔 RPC，杜绝网关堵塞、系统出错（3000）与 remoteLog（999）超限
}

- (void)notifyActiveH5PageToRefresh {
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSTimeInterval lastRefreshTime = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - lastRefreshTime < 3.0) return; // 频率限制，避免狂刷
        lastRefreshTime = now;
        
        NSMutableSet *targets = [NSMutableSet set];
        // 关键保护：绝不向森林首页 bridge (self.jsBridge) 乱发刷新事件，避免导致首页排行榜或PK榜重新渲染/重置死锁！
        for (PSDJsBridge *b in @[self.farmBridge ?: (id)[NSNull null], self.oceanBridge ?: (id)[NSNull null], self.aiFishBridge ?: (id)[NSNull null], self.rewardTaskBridge ?: (id)[NSNull null], self.lotteryBridge ?: (id)[NSNull null], self.monopolyBridge ?: (id)[NSNull null]]) {
            if (b != (id)[NSNull null] && b != self.jsBridge && [b respondsToSelector:@selector(contentView)]) {
                id cv = [b contentView];
                if (cv) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv) [targets addObject:wv];
                }
            }
        }
        if (!targets.count) return;
        
        // 关键修复：坚决移除 'pullRefresh'！严禁模拟下拉刷新重置页面视图与 Tab 选中状态！
        // 仅派发轻量级 pageResume / resume 事件通知任务抽屉列表更新
        NSString *js = @"(()=>{try{const evs=['pageResume','resume'];evs.forEach(t=>{try{document.dispatchEvent(new CustomEvent(t,{bubbles:true,cancelable:true,data:{}}));}catch(_){try{const e=document.createEvent('HTMLEvents');e.initEvent(t,true,true);document.dispatchEvent(e);}catch(__){}}try{window.dispatchEvent(new Event(t));}catch(_){}});}catch(_){}try{if(window.AlipayJSBridge){if(window.AlipayJSBridge.fireEvent){try{window.AlipayJSBridge.fireEvent('pageResume');}catch(_){}try{window.AlipayJSBridge.fireEvent('resume');}catch(_){}}if(window.AlipayJSBridge.call){try{window.AlipayJSBridge.call('pageResume');}catch(_){}}}}catch(_){}})();";
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        
        SEL resumeSel = NSSelectorFromString(@"contentViewDidResume");
        for (id target in targets) {
            if ([target respondsToSelector:resumeSel]) {
                @try { ((void (*)(id, SEL))objc_msgSend)(target, resumeSel); } @catch (NSException *e) {}
            }
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, nil);
                } @catch (NSException *e) {}
            }
        }
    });
}

static BOOL sHasPerformedWorkInCurrentVitalityRound = NO;
static NSInteger sVitalityAutoRefreshRounds = 0;
static BOOL sVitalityRefreshPending = NO;
static const NSInteger kMaxVitalityAutoRefreshRounds = 8;

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = navigationAction.request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
    } else {
        // 阻止拉起外部 App，保持前台稳定
        decisionHandler(WKNavigationActionPolicyCancel);
    }
}

static WKWebView *sSilentTaskWebView = nil;

static void silentlyPrefetchTaskUrl(NSString *jumpUrl) {
    if (!jumpUrl.length) return;
    NSString *cleanUrl = jumpUrl;
    if ([jumpUrl containsString:@"url="]) {
        NSRange r = [jumpUrl rangeOfString:@"url="];
        NSString *sub = [jumpUrl substringFromIndex:r.location + 4];
        NSRange amp = [sub rangeOfString:@"&"];
        if (amp.location != NSNotFound) {
            NSString *candidate = [sub substringToIndex:amp.location];
            NSString *dec = [candidate stringByRemovingPercentEncoding] ?: candidate;
            if ([dec hasPrefix:@"http://"] || [dec hasPrefix:@"https://"]) {
                cleanUrl = dec;
            } else {
                cleanUrl = [sub stringByRemovingPercentEncoding] ?: sub;
            }
        } else {
            cleanUrl = [sub stringByRemovingPercentEncoding] ?: sub;
        }
    }
    if ([cleanUrl hasPrefix:@"http://"] || [cleanUrl hasPrefix:@"https://"]) {
        NSURL *reqUrl = [NSURL URLWithString:cleanUrl];
        if (reqUrl) {
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:reqUrl cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
            NSString *ua = @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Nebula AlipayDefined(nt:WIFI,ws:393|759,fx:393|852) AliApp(AP/12.12.16.6000) AlipayClient/12.12.16.6000 Language/zh-Hans";
            [req setValue:ua forHTTPHeaderField:@"User-Agent"];
            [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(__unused NSData *d, __unused NSURLResponse *res, __unused NSError *err){}] resume];
            
            // 针对淘宝/导流等需执行前端鉴权的外链，在离屏纯静默微型 WebView 中加载（严禁 pushWindow 弹窗以防唤起外部 App 与绿屏卡死）
            BOOL isTaobaoOrDaoliu = [cleanUrl containsString:@"taobao.com"] || [cleanUrl containsString:@"starlink"] || [cleanUrl containsString:@"tmall.com"] || [cleanUrl containsString:@"goofish.com"] || [cleanUrl containsString:@"qiandao"] || [jumpUrl containsString:@"taobao"] || [jumpUrl containsString:@"starlink"];
            if (isTaobaoOrDaoliu) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    @try {
                        if (!sSilentTaskWebView) {
                            WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
                            config.applicationNameForUserAgent = @"Nebula AlipayDefined(nt:WIFI,ws:393|759,fx:393|852) AliApp(AP/12.12.16.6000) AlipayClient/12.12.16.6000 Language/zh-Hans";
                            sSilentTaskWebView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 1, 1) configuration:config];
                            sSilentTaskWebView.customUserAgent = ua;
                            sSilentTaskWebView.alpha = 0.01;
                            sSilentTaskWebView.hidden = YES;
                            sSilentTaskWebView.navigationDelegate = [AntForestManager sharedInstance];
                        }
                        [sSilentTaskWebView loadRequest:req];
                    } @catch (NSException *e) {}
                });
            }
        }
    }
}

- (void)executeNextVitalityTask {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            if (!isWithinTaskActiveHours()) {
                // 凌晨 00:00 ~ 07:00 期间：仅允许执行每日签到（action == sign），常规做任务坚决挂起等待早7点
                NSDictionary *headItem = nil;
                @synchronized(self) {
                    headItem = vitalityTaskQueue.firstObject;
                }
                if (!headItem || ![headItem[@"action"] isEqualToString:@"sign"]) {
                    @synchronized(self) {
                        [vitalityTaskQueue removeAllObjects];
                        vitalityTaskRunning = NO;
                        gCurrentExecutingTaskKey = nil;
                        gCurrentExecutingTaskIsMultiStage = NO;
                    }
                    return;
                }
            }
            if (!self.rewardTaskBridge && self.jsBridge) {
                self.rewardTaskBridge = self.jsBridge;
            }
            BOOL anyTaskEnabled = self.enableAutoRewardTasks || self.enableAutoOceanTasks || self.enableAutoAIFish || self.enableAutoDodoTasks || self.enableAutoFarmTasks || self.enableAutoPatrolNew;
            PSDJsBridge *anyBridge = self.rewardTaskBridge ?: self.oceanBridge ?: self.aiFishBridge ?: self.dodoBridge ?: self.farmBridge ?: self.monopolyBridge ?: self.jsBridge;
            if (!anyTaskEnabled || !anyBridge) {
                @synchronized(self) {
                    vitalityTaskRunning = NO;
                    gCurrentExecutingTaskKey = nil;
                    gCurrentExecutingTaskIsMultiStage = NO;
                }
                return;
            }
            
            static NSMutableSet<NSString *> *sExecutedScenesInCurrentRound = nil;
            static NSString *sLastExecutedSceneCode = nil;
            NSDictionary *item = nil;
            @synchronized(self) {
                if (!vitalityTaskQueue.count) {
                    vitalityTaskRunning = NO;
                    gCurrentExecutingTaskKey = nil;
                    gCurrentExecutingTaskIsMultiStage = NO;
                    NSSet<NSString *> *executedScenes = [sExecutedScenesInCurrentRound copy];
                    [sExecutedScenesInCurrentRound removeAllObjects];
                    
                    if (sHasPerformedWorkInCurrentVitalityRound && sVitalityAutoRefreshRounds < kMaxVitalityAutoRefreshRounds) {
                        sHasPerformedWorkInCurrentVitalityRound = NO;
                        sVitalityAutoRefreshRounds++;
                        sVitalityRefreshPending = YES;
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            sVitalityRefreshPending = NO;
                        });
                        
                        if ([executedScenes containsObject:@"FARM"] && sVitalityAutoRefreshRounds <= 2) {
                            [self recordStage:@"芭芭农场：本批次任务已执行完毕，2.5秒后刷新拉取农场任务最新进度..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryFarmTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"MONOPOLY"]) {
                            [self recordStage:@"新版保护地：本批次任务已执行完毕，2.5秒后刷新保护地任务列表..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryMonopolyTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"OCEAN"] || [sLastExecutedSceneCode containsString:@"OCEAN"]) {
                            [self recordStage:@"神奇海洋：本批次任务已执行完毕，2.5秒后刷新拉取海洋任务最新进度..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryOceanTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"AIFISH"]) {
                            [self recordStage:@"AI摸鱼：本批次任务已执行完毕，2.5秒后刷新拉取摸鱼任务最新进度..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryAIFishTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"DODO"]) {
                            [self recordStage:@"神奇物种：本批次任务已执行完毕，2.5秒后刷新拉取物种任务最新进度..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryDodoTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"DRAW"]) {
                            [self recordStage:@"森林寻宝：本批次任务已执行完毕，2.5秒后自动刷新寻宝与大奖..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryLotteryTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"LEYUAN"]) {
                            [self recordStage:@"绿洲乐园：本批次任务已执行完毕，2.5秒后刷新拉取乐园任务与宝箱奖励..."];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [self queryLeyuanTaskListWithForce:YES];
                                [self notifyActiveH5PageToRefresh];
                            });
                        }
                        if ([executedScenes containsObject:@"VITALITY"] || !executedScenes.count) {
                            if (self.enableAutoRewardTasks) {
                                if (isWithinTaskActiveHours()) {
                                    [self claimVitalityStageAwardsIfNeeded];
                                    [self recordStage:@"领奖励：本批次任务已执行完毕，2.5秒后自动刷新拉取新解锁任务与阶梯大奖..."];
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        [self queryVitalityTaskListWithForce:YES];
                                        [self claimAllVisibleRewardTaskRewardsOnWebView];
                                        [self notifyActiveH5PageToRefresh];
                                    });
                                } else {
                                    [self recordStage:[NSString stringWithFormat:@"领奖励：今日能量签到已完成，常规做任务已挂起等待 %@ 后执行", getTaskActiveStartTimeString()]];
                                }
                            }
                        }
                    } else {
                        BOOL didWork = sHasPerformedWorkInCurrentVitalityRound;
                        sHasPerformedWorkInCurrentVitalityRound = NO;
                        // 严禁在此立即清零 sVitalityAutoRefreshRounds！保持上限状态，交由 autoCollectBubbles 新一轮扫描重置，彻底杜绝同周期自旋死循环
                        sVitalityAutoRefreshRounds = kMaxVitalityAutoRefreshRounds;
                        sVitalityRefreshPending = NO;
                        if (didWork) {
                            if ([executedScenes containsObject:@"FARM"]) {
                                [self recordStage:@"芭芭农场：当前所有任务奖励已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"OCEAN"]) {
                                [self recordStage:@"神奇海洋：当前所有有效海洋任务与拼图已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"AIFISH"]) {
                                [self recordStage:@"AI摸鱼：当前所有任务奖励已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"MONOPOLY"]) {
                                [self recordStage:@"新版保护地：当前所有任务奖励已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"DRAW"]) {
                                [self recordStage:@"森林寻宝：当前所有任务奖励已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"LEYUAN"]) {
                                [self recordStage:@"绿洲乐园：当前所有任务奖励已全部领取完毕"];
                            }
                            if ([executedScenes containsObject:@"VITALITY"] || !executedScenes.count) {
                                if (self.enableAutoRewardTasks) {
                                    if (isWithinTaskActiveHours()) {
                                        [self claimVitalityStageAwardsIfNeeded];
                                        [self recordStage:@"领奖励：本轮常规任务与阶梯大奖已全部调度执行完毕"];
                                    } else {
                                        [self recordStage:[NSString stringWithFormat:@"领奖励：今日能量签到已完成，常规做任务已挂起等待 %@ 后执行", getTaskActiveStartTimeString()]];
                                    }
                                }
                            }
                        }
                        [self notifyActiveH5PageToRefresh];
                    }
                    return;
                }
                vitalityTaskRunning = YES;
                item = [vitalityTaskQueue firstObject];
                if (item) {
                    [vitalityTaskQueue removeObjectAtIndex:0];
                }
            }
            
            if (![item isKindOfClass:NSDictionary.class]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    [self executeNextVitalityTask];
                });
                return;
            }
            
            PSDJsBridge *bridge = self.rewardTaskBridge;
            NSString *sceneCode = [item[@"sceneCode"] isKindOfClass:NSString.class] ? [item[@"sceneCode"] copy] : @"ANTFOREST_VITALITY_TASK";
            NSString *itemPrefix = [item[@"scenePrefix"] isKindOfClass:NSString.class] ? [item[@"scenePrefix"] copy] : nil;
            BOOL isFarmScene = [itemPrefix isEqualToString:@"芭芭农场"] || [sceneCode containsString:@"FARM"] || [sceneCode containsString:@"ORCHARD"] || [sceneCode isEqualToString:@"10021"] || [sceneCode isEqualToString:@"3646"] || [sceneCode hasPrefix:@"BABA_"];
            BOOL isMonopolyScene = [sceneCode containsString:@"MONOPOLY"] || [sceneCode containsString:@"HSDWY"];
            BOOL isLotteryScene = [sceneCode containsString:@"NORMAL_DRAW"] || [sceneCode containsString:@"ACTIVITY_DRAW"] || [sceneCode containsString:@"DRAW"] || [sceneCode containsString:@"LOTTERY"];
            BOOL isAIFishScene = [itemPrefix isEqualToString:@"AI摸鱼"] || [sceneCode containsString:@"AIFISH"];
            BOOL isOceanScene = !isAIFishScene && ([itemPrefix isEqualToString:@"神奇海洋"] || [sceneCode containsString:@"RESCUE"] || [sceneCode containsString:@"OCEAN"]);
            BOOL isDodoScene = [itemPrefix isEqualToString:@"神奇物种"] || [sceneCode containsString:@"ANTDODO"] || [sceneCode containsString:@"DODO"];
            BOOL isLeyuanScene = [itemPrefix isEqualToString:@"绿洲乐园"] || [sceneCode containsString:@"LEYUAN"];
            if (isAIFishScene) {
                bridge = self.aiFishBridge ?: self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (isOceanScene) {
                bridge = self.oceanBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (isDodoScene) {
                bridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (isLeyuanScene) {
                bridge = self.rewardTaskBridge ?: self.jsBridge;
            } else if (isFarmScene) {
                bridge = self.farmBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (isMonopolyScene) {
                bridge = self.monopolyBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (isLotteryScene) {
                bridge = self.lotteryBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            } else if (!bridge) {
                bridge = self.jsBridge;
            }
            if (!bridge) {
                NSString *modTag = isMonopolyScene ? @"新版保护地" : (isLotteryScene ? @"森林寻宝" : (isLeyuanScene ? @"绿洲乐园" : (isOceanScene ? @"神奇海洋" : (isFarmScene ? @"芭芭农场" : (isDodoScene ? @"神奇物种" : ([sceneCode containsString:@"AIFISH"] ? @"AI摸鱼" : @"领奖励"))))));
                [self recordStage:[NSString stringWithFormat:@"%@：当前未处于对应界面，跳过本任务调度", modTag]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self executeNextVitalityTask];
                });
                return;
            }
            
            NSString *action = [item[@"action"] isKindOfClass:NSString.class] ? [item[@"action"] copy] : @"";
            NSString *title = [item[@"title"] isKindOfClass:NSString.class] ? [item[@"title"] copy] : @"任务";
            NSString *awardName = [item[@"awardName"] isKindOfClass:NSString.class] ? [item[@"awardName"] copy] : @"奖励";
            NSString *taskType = [item[@"taskType"] isKindOfClass:NSString.class] ? [item[@"taskType"] copy] : @"";
            NSString *sceneTag = isFarmScene ? @"FARM" :
                                (isMonopolyScene ? @"MONOPOLY" :
                                (isOceanScene ? @"OCEAN" :
                                (isDodoScene ? @"DODO" :
                                (isLeyuanScene ? @"LEYUAN" :
                                ([sceneCode containsString:@"AIFISH"] ? @"AIFISH" :
                                (isLotteryScene ? @"DRAW" : @"VITALITY"))))));
            sLastExecutedSceneCode = isFarmScene ? @"ANTFARM_ORCHARD_TASK_V2" : [sceneCode copy];
            @synchronized(self) {
                if (!sExecutedScenesInCurrentRound) {
                    sExecutedScenesInCurrentRound = [NSMutableSet set];
                }
                [sExecutedScenesInCurrentRound addObject:sceneTag];
            }
            BOOL isAcc = [item[@"isAcc"] respondsToSelector:@selector(boolValue)] ? [item[@"isAcc"] boolValue] : NO;
            
            NSString *taskKey = taskType.length ? [NSString stringWithFormat:@"%@:%@", sceneCode, taskType] : nil;
            gCurrentExecutingTaskKey = taskKey;
            gCurrentExecutingTaskTitle = title;
            gCurrentExecutingTaskAwardName = awardName;
            BOOL isMultiIncomplete = isMultiStageIncompleteTask(title, 0, 0) || [item[@"isMultiStage"] boolValue];
            gCurrentExecutingTaskIsMultiStage = isMultiIncomplete;
            
            if (taskKey.length) {
                BOOL isDone = NO;
                @synchronized(self) {
                    if (!isMultiIncomplete) {
                        if ([gDailyFailedTasks containsObject:taskKey]) {
                            isDone = YES;
                        } else if (![action isEqualToString:@"receive"] && [gDailyCompletedTasks containsObject:taskKey] && !isFarmScene) {
                            // 农场任务在服务端确认已领取前不以本地缓存阻断
                            isDone = YES;
                        }
                    }
                }
                if (isDone) {
                    // 今日已完成或已确认不可做，异步出队处理下一个，彻底杜绝同步栈深递归与主线程假死
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self executeNextVitalityTask];
                    });
                    return;
                }
            }
            
            // 签到绝对前置锁：未完成签到前，挂起常规领奖励任务，杜绝未签到先做任务导致今日累计阶梯奖励被吞
            if (self.enableAutoRewardTasks && ![action isEqualToString:@"sign"] && ([sceneCode isEqualToString:@"ANTFOREST_VITALITY_TASK"] || [itemPrefix isEqualToString:@"领奖励"])) {
                BOOL isSigned = NO;
                @synchronized(self) {
                    isSigned = [gDailyCompletedTasks containsObject:@"SIGN_TODAY"];
                }
                if (!isSigned) {
                    static NSUInteger sSignWaitAttempts = 0;
                    if (sSignWaitAttempts < 10) {
                        sSignWaitAttempts++;
                        @synchronized(self) {
                            [vitalityTaskQueue insertObject:item atIndex:0];
                            vitalityTaskRunning = NO;
                        }
                        static NSTimeInterval sLastSignPromptTime = 0;
                        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                        if (now - sLastSignPromptTime > 5.0) {
                            sLastSignPromptTime = now;
                            [self recordStage:@"领奖励：签到尚未完成，常规任务暂挂起等待签到就绪（保护阶梯奖励）..."];
                            [self signVitalityTask:@"" sceneCode:@"ANTFOREST_ENERGY_TASK_SIGN"];
                            [self queryVitalityTaskListWithForce:YES];
                        }
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            @synchronized(self) {
                                if (!vitalityTaskRunning && vitalityTaskQueue.count > 0) {
                                    [self executeNextVitalityTask];
                                }
                            }
                        });
                        return;
                    }
                    // 超过重试上限仍未完成签到：严禁穿透强行执行常规任务！
                    sSignWaitAttempts = 0;
                    [self recordStage:@"领奖励：签到尚未就绪，为防止消耗任务次数导致阶梯奖励被吞，已清空待执行任务队列，等待签到完成后自动重拉..."];
                    @synchronized(self) {
                        [vitalityTaskQueue removeAllObjects];
                        vitalityTaskRunning = NO;
                    }
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self signVitalityTask:@"" sceneCode:@"ANTFOREST_ENERGY_TASK_SIGN"];
                        [self queryVitalityTaskListWithForce:YES];
                    });
                    return;
                }
            }
            
            NSString *scenePrefix = itemPrefix ?: @"领奖励";
            if ([sceneCode containsString:@"RESCUE"] || [sceneCode containsString:@"OCEAN"]) {
                scenePrefix = @"神奇海洋";
            } else if ([sceneCode containsString:@"AIFISH"]) {
                scenePrefix = @"AI摸鱼";
            } else if (isLeyuanScene) {
                scenePrefix = @"绿洲乐园";
            } else if (isFarmScene) {
                scenePrefix = @"芭芭农场";
            } else if ([sceneCode containsString:@"MONOPOLY"]) {
                scenePrefix = @"新版保护地";
            } else if ([sceneCode containsString:@"NORMAL_DRAW"] || [sceneCode containsString:@"ACTIVITY_DRAW"] || [sceneCode containsString:@"DRAW"]) {
                scenePrefix = @"森林寻宝";
            } else if (isAcc || [taskType hasPrefix:@"acc_task_energy_"]) {
                scenePrefix = @"阶梯大奖";
            }
            
            sHasPerformedWorkInCurrentVitalityRound = YES;
            
            if ([action isEqualToString:@"sign"]) {
                NSString *signId = [item[@"signId"] isKindOfClass:NSString.class] ? [item[@"signId"] copy] : @"";
                NSString *signScene = [item[@"sceneCode"] isKindOfClass:NSString.class] ? [item[@"sceneCode"] copy] : @"ANTFOREST_ENERGY_TASK_SIGN";
                if (!signId.length) {
                    [self recordStage:[NSString stringWithFormat:@"%@：正在获取签到实体并执行每日签到...", scenePrefix]];
                    [self signVitalityTask:@"" sceneCode:signScene];
                    [self queryVitalityTaskListWithForce:YES];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self executeNextVitalityTask];
                    });
                    return;
                }
                [self recordStage:[NSString stringWithFormat:@"%@：正在完成每日签到...", scenePrefix]];
                [self signVitalityTask:signId sceneCode:signScene];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self executeNextVitalityTask];
                });
                return;
            } else if ([action isEqualToString:@"exchange"]) {
                NSString *caQuotaId = [item[@"caQuotaId"] isKindOfClass:NSString.class] ? [item[@"caQuotaId"] copy] : @"";
                [self recordStage:[NSString stringWithFormat:@"%@：正在兑换“%@”...", scenePrefix, title]];
                if (taskKey.length) {
                    @synchronized(self) {
                        if (!gVitalityTaskRetryCounts) gVitalityTaskRetryCounts = [NSMutableDictionary dictionary];
                        NSInteger curr = [gVitalityTaskRetryCounts[taskKey] integerValue];
                        gVitalityTaskRetryCounts[taskKey] = @(curr + 1);
                    }
                }
                [self exchangeVitalityTaskAsset:taskType sceneCode:sceneCode taskTitle:title caQuotaId:caQuotaId];
            } else if ([action isEqualToString:@"browse"]) {
                NSString *jumpUrl = [item[@"jumpUrl"] isKindOfClass:NSString.class] ? [item[@"jumpUrl"] copy] : @"";
                NSInteger seconds = [item[@"browseSeconds"] respondsToSelector:@selector(integerValue)] ? [item[@"browseSeconds"] integerValue] : 15;
                if (seconds <= 0) seconds = 15;
                [self recordStage:[NSString stringWithFormat:@"%@：正在执行“%@”（浏览 %ld 秒）...", scenePrefix, title, (long)seconds]];
                
                if (taskKey.length) {
                    @synchronized(self) {
                        if (isFarmScene) {
                            if (!gFarmTaskRetryCounts) gFarmTaskRetryCounts = [NSMutableDictionary dictionary];
                            NSInteger stage = [item[@"stageIndex"] respondsToSelector:@selector(integerValue)] ? [item[@"stageIndex"] integerValue] : 0;
                            NSString *retryKey = isMultiIncomplete ? [NSString stringWithFormat:@"%@:stage_%ld", taskKey, (long)stage] : taskKey;
                            NSInteger curr = [gFarmTaskRetryCounts[retryKey] integerValue];
                            gFarmTaskRetryCounts[retryKey] = @(curr + 1);
                        } else {
                            if (!gVitalityTaskRetryCounts) gVitalityTaskRetryCounts = [NSMutableDictionary dictionary];
                            NSInteger curr = [gVitalityTaskRetryCounts[taskKey] integerValue];
                            gVitalityTaskRetryCounts[taskKey] = @(curr + 1);
                        }
                    }
                }
                
                // 1. 优先调用 applyTask 注册“去完成”激活状态（仅限非农场场景，农场场景不支持该 RPC）
                if (!isFarmScene) {
                    [self applyVitalityTask:taskType sceneCode:sceneCode taskTitle:title];
                }
                
                // 2. 如果有 jumpUrl，进行后台真实预取以满足服务端激活校验；若为小游戏/跨App跳转链接，同步补发无 UI 上报
                silentlyPrefetchTaskUrl(jumpUrl);
                [self submitMiniGameEnterEventsForJumpUrl:jumpUrl sceneCode:sceneCode bridge:bridge];
                [self submitThirdPartyJumpMtopForJumpUrl:jumpUrl sceneCode:sceneCode taskType:taskType bridge:bridge];
                
                NSString *capturedTaskType = [taskType copy];
                NSString *capturedSceneCode = [sceneCode copy];
                NSString *capturedTitle = [title copy];
                NSString *capturedAwardName = [awardName copy];
                NSString *capturedScenePrefix = [scenePrefix copy];
                BOOL isMulti = [item[@"isMultiStage"] boolValue];
                
                // 停留指定时长后完成任务，并等待 finishTask 写入后再提交领奖
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds + 1.0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    @try {
                        [self finishVitalityTask:capturedTaskType sceneCode:capturedSceneCode taskTitle:capturedTitle];
                    } @catch (NSException *e) {}
                    
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        // 浏览/导流类任务已后台预取 jumpUrl 并完成倒计时停留，始终提交 receiveVitalityTaskAward 尝试领奖，绝不被单个旧版 finishTask RPC 的 400000040 阻断
                        @try {
                            [self receiveVitalityTaskAward:capturedTaskType sceneCode:capturedSceneCode taskTitle:capturedTitle awardName:capturedAwardName];
                            [self recordStage:[NSString stringWithFormat:@"%@：浏览“%@”完成，正在提交领奖...", capturedScenePrefix, capturedTitle]];
                        } @catch (NSException *e) {}
                        
                        double delayAfter = 1.2 + (arc4random_uniform(500) / 1000.0);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delayAfter * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if (isMulti && taskKey.length) {
                                @synchronized(self) {
                                    // 仅移除已完成缓存以便多阶段推进，绝不抹除 gDailyFailedTasks（防止 400000040 不可做任务死循环反复等 30 秒）
                                    if (![gDailyFailedTasks containsObject:taskKey]) {
                                        [gDailyCompletedTasks removeObject:taskKey];
                                        saveDailyTaskCache();
                                    }
                                }
                            }
                            [self executeNextVitalityTask];
                        });
                    });
                });
                return;
            } else if ([action isEqualToString:@"finish"]) {
                [self recordStage:[NSString stringWithFormat:@"%@：正在完成“%@”...", scenePrefix, title]];
                if (taskKey.length) {
                    @synchronized(self) {
                        if (isFarmScene) {
                            if (!gFarmTaskRetryCounts) gFarmTaskRetryCounts = [NSMutableDictionary dictionary];
                            NSInteger stage = [item[@"stageIndex"] respondsToSelector:@selector(integerValue)] ? [item[@"stageIndex"] integerValue] : 0;
                            NSString *retryKey = isMultiIncomplete ? [NSString stringWithFormat:@"%@:stage_%ld", taskKey, (long)stage] : taskKey;
                            NSInteger curr = [gFarmTaskRetryCounts[retryKey] integerValue];
                            gFarmTaskRetryCounts[retryKey] = @(curr + 1);
                        } else {
                            if (!gVitalityTaskRetryCounts) gVitalityTaskRetryCounts = [NSMutableDictionary dictionary];
                            NSInteger curr = [gVitalityTaskRetryCounts[taskKey] integerValue];
                            gVitalityTaskRetryCounts[taskKey] = @(curr + 1);
                        }
                    }
                }
                NSString *targetJumpUrl = [item[@"jumpUrl"] isKindOfClass:NSString.class] ? item[@"jumpUrl"] : nil;
                if (targetJumpUrl.length) {
                    silentlyPrefetchTaskUrl(targetJumpUrl);
                    PSDJsBridge *taskBridge = self.rewardTaskBridge ?: self.jsBridge;
                    [self submitMiniGameEnterEventsForJumpUrl:targetJumpUrl sceneCode:sceneCode bridge:taskBridge];
                    [self submitThirdPartyJumpMtopForJumpUrl:targetJumpUrl sceneCode:sceneCode taskType:taskType bridge:taskBridge];
                }
                if (!isFarmScene) {
                    [self applyVitalityTask:taskType sceneCode:sceneCode taskTitle:title];
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self finishVitalityTask:taskType sceneCode:sceneCode taskTitle:title];
                });
            } else if ([action isEqualToString:@"receive"]) {
                if (taskKey.length) {
                    @synchronized(self) {
                        if (!gVitalityTaskRetryCounts) gVitalityTaskRetryCounts = [NSMutableDictionary dictionary];
                        NSInteger curr = [gVitalityTaskRetryCounts[taskKey] integerValue];
                        gVitalityTaskRetryCounts[taskKey] = @(curr + 1);
                    }
                }
                BOOL isRawAccTitle = [title containsString:@"#"] || [title hasPrefix:@"acc_"] || [title hasPrefix:@"ANTFOREST_"];
                NSString *displayTitle = (isAcc || [scenePrefix isEqualToString:@"阶梯大奖"]) ? ((isRawAccTitle || !title.length) ? @"今日累计阶梯奖励" : title) : title;
                if ([scenePrefix isEqualToString:@"阶梯大奖"]) {
                    [self recordStage:[NSString stringWithFormat:@"阶梯大奖：正在领取%@（%@）...", displayTitle, awardName]];
                } else {
                    [self recordStage:[NSString stringWithFormat:@"%@：正在领取“%@”（%@）...", scenePrefix, displayTitle, awardName]];
                }
                [self receiveVitalityTaskAward:taskType sceneCode:sceneCode taskTitle:displayTitle awardName:awardName];
            }
            
            double delaySec = 1.0 + (arc4random_uniform(800) / 1000.0);
            if ([action isEqualToString:@"finish"]) {
                delaySec = 2.5 + (arc4random_uniform(500) / 1000.0);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (isMultiIncomplete && taskKey.length) {
                    @synchronized(self) {
                        if (![gDailyFailedTasks containsObject:taskKey]) {
                            [gDailyCompletedTasks removeObject:taskKey];
                            saveDailyTaskCache();
                        }
                    }
                }
                [self executeNextVitalityTask];
            });
        } @catch (NSException *e) {
            NSLog(@"[AntForestPort][VitalityTask] Exception in executeNextVitalityTask: %@", e);
            @synchronized(self) { vitalityTaskRunning = NO; }
        }
    });
}

static BOOL isMultiStageIncompleteTask(NSString *title, NSInteger progress, NSInteger require) {
    if (require > 1 && progress < require) return YES;
    if (!title.length) return NO;
    static NSRegularExpression *stageRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        stageRegex = [NSRegularExpression regularExpressionWithPattern:@"(?:\\(|（)?(\\d+)\\s*/\\s*(\\d+)(?:\\)|）)?" options:0 error:nil];
    });
    NSTextCheckingResult *match = [stageRegex firstMatchInString:title options:0 range:NSMakeRange(0, title.length)];
    if (match && match.numberOfRanges > 2) {
        NSInteger cur = [[title substringWithRange:[match rangeAtIndex:1]] integerValue];
        NSInteger total = [[title substringWithRange:[match rangeAtIndex:2]] integerValue];
        if (total > 1 && cur < total) {
            return YES;
        }
    }
    return NO;
}

static BOOL isMultiStageTaskFromDict(NSDictionary *taskDict, NSDictionary *baseInfo, NSDictionary *bizInfo) {
    if (![taskDict isKindOfClass:NSDictionary.class] && ![baseInfo isKindOfClass:NSDictionary.class]) return NO;
    
    // 1. 结构化 rightsTimesLimit 与已领/已完成次数判断
    NSDictionary *rights = [taskDict[@"taskRights"] isKindOfClass:NSDictionary.class] ? taskDict[@"taskRights"] : ([baseInfo[@"taskRights"] isKindOfClass:NSDictionary.class] ? baseInfo[@"taskRights"] : nil);
    NSInteger limit = [rights[@"rightsTimesLimit"] integerValue];
    NSInteger received = [rights[@"alreadyReceiveAwardCount"] integerValue];
    NSInteger rightsTimes = [rights[@"rightsTimes"] integerValue];
    if (limit <= 0) limit = [taskDict[@"rightsTimesLimit"] integerValue];
    if (limit <= 0) limit = [baseInfo[@"rightsTimesLimit"] integerValue];
    if (received <= 0) received = [taskDict[@"alreadyReceiveAwardCount"] integerValue];
    if (received <= 0) received = [baseInfo[@"alreadyReceiveAwardCount"] integerValue];
    if (rightsTimes <= 0) rightsTimes = [taskDict[@"rightsTimes"] integerValue];
    if (rightsTimes <= 0) rightsTimes = [baseInfo[@"rightsTimes"] integerValue];
    
    // 从 extend 解析 alreadyReceiveAwardCount
    if (received <= 0) {
        id extendVal = taskDict[@"extend"] ?: baseInfo[@"extend"];
        NSDictionary *extendDict = nil;
        if ([extendVal isKindOfClass:NSDictionary.class]) {
            extendDict = extendVal;
        } else if ([extendVal isKindOfClass:NSString.class]) {
            extendDict = [NSJSONSerialization JSONObjectWithData:[extendVal dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        }
        if (extendDict[@"alreadyReceiveAwardCount"]) {
            received = [extendDict[@"alreadyReceiveAwardCount"] integerValue];
        }
    }
    
    // 从 bizInfo 解析 canDoTaskTimesLimit 和 doneTimes
    id bizVal = taskDict[@"bizInfo"] ?: baseInfo[@"bizInfo"];
    NSDictionary *bDict = [bizInfo isKindOfClass:NSDictionary.class] ? bizInfo : nil;
    if (!bDict && [bizVal isKindOfClass:NSString.class]) {
        NSData *bd = [(NSString *)bizVal dataUsingEncoding:NSUTF8StringEncoding];
        if (bd) bDict = [NSJSONSerialization JSONObjectWithData:bd options:0 error:nil];
    }
    if ([bDict isKindOfClass:NSDictionary.class]) {
        if (limit <= 0 && bDict[@"canDoTaskTimesLimit"]) {
            limit = [bDict[@"canDoTaskTimesLimit"] integerValue];
        }
        if (bDict[@"doneTimes"]) {
            NSInteger dt = [bDict[@"doneTimes"] integerValue];
            if (dt > rightsTimes) rightsTimes = dt;
        }
        if (bDict[@"taskDoneTimes"]) {
            NSInteger tdt = [bDict[@"taskDoneTimes"] integerValue];
            if (tdt > rightsTimes) rightsTimes = tdt;
        }
    }
    NSString *bizStr = [bizVal isKindOfClass:NSString.class] ? (NSString *)bizVal : @"";
    if (bizStr.length > 0) {
        if (limit <= 0 && [bizStr containsString:@"canDoTaskTimesLimit="]) {
            static NSRegularExpression *limitRegex = nil;
            static dispatch_once_t onceLimit;
            dispatch_once(&onceLimit, ^{
                limitRegex = [NSRegularExpression regularExpressionWithPattern:@"canDoTaskTimesLimit=(\\d+)" options:0 error:nil];
            });
            NSTextCheckingResult *m = [limitRegex firstMatchInString:bizStr options:0 range:NSMakeRange(0, bizStr.length)];
            if (m && m.numberOfRanges > 1) {
                limit = [[bizStr substringWithRange:[m rangeAtIndex:1]] integerValue];
            }
        }
        if ([bizStr containsString:@"doneTimes="] || [bizStr containsString:@"taskDoneTimes="]) {
            static NSRegularExpression *doneRegex = nil;
            static dispatch_once_t onceDone;
            dispatch_once(&onceDone, ^{
                doneRegex = [NSRegularExpression regularExpressionWithPattern:@"(?:taskDoneTimes|doneTimes)=(\\d+)" options:0 error:nil];
            });
            NSTextCheckingResult *m = [doneRegex firstMatchInString:bizStr options:0 range:NSMakeRange(0, bizStr.length)];
            if (m && m.numberOfRanges > 1) {
                NSInteger dt = [[bizStr substringWithRange:[m rangeAtIndex:1]] integerValue];
                if (dt > rightsTimes) rightsTimes = dt;
            }
        }
    }
    
    NSInteger awardCount = [rights[@"awardCount"] integerValue];
    if (awardCount <= 0) awardCount = [taskDict[@"awardCount"] integerValue];
    if (awardCount <= 0) awardCount = [baseInfo[@"awardCount"] integerValue];
    
    if (limit > 1 && rightsTimes < limit) {
        return YES;
    }
    
    NSInteger taskRequire = [baseInfo[@"taskRequire"] integerValue];
    NSInteger taskProgress = [baseInfo[@"taskProgress"] integerValue];
    if (taskRequire > 1 && taskProgress < taskRequire) {
        return YES;
    }
    
    // 芭芭农场“逛好物”类多阶段连续浏览任务判断（副标题通常包含“多次”，单次500最高1500）
    NSDictionary *disp = [taskDict[@"taskDisplayConfig"] isKindOfClass:NSDictionary.class] ? taskDict[@"taskDisplayConfig"] : nil;
    NSString *tTitle = [disp[@"title"] isKindOfClass:NSString.class] ? disp[@"title"] : @"";
    NSString *subTitle = [disp[@"subTitle"] isKindOfClass:NSString.class] ? disp[@"subTitle"] : @"";
    id taskIdVal = taskDict[@"taskId"] ?: taskDict[@"taskType"];
    NSString *tId = [taskIdVal respondsToSelector:@selector(stringValue)] ? [taskIdVal stringValue] : (NSString *)taskIdVal;
    if ([tId isEqualToString:@"70000"] || [tTitle containsString:@"逛好物"] || [subTitle containsString:@"多次"]) {
        return YES;
    }
    
    return NO;
}

static NSInteger extractTaskBrowseSeconds(NSDictionary *baseInfo, NSDictionary *bizInfo, NSString *taskTitle) {
    NSString *title = taskTitle ?: @"";
    NSString *taskType = @"";
    if ([baseInfo isKindOfClass:NSDictionary.class]) {
        taskType = baseInfo[@"taskType"] ?: baseInfo[@"taskId"] ?: @"";
        if (!taskType.length && [baseInfo[@"taskBaseInfo"] isKindOfClass:NSDictionary.class]) {
            taskType = baseInfo[@"taskBaseInfo"][@"taskType"] ?: baseInfo[@"taskBaseInfo"][@"taskId"] ?: @"";
        }
        if (!taskType.length && [baseInfo[@"taobaoTaskParams"] isKindOfClass:NSDictionary.class]) {
            taskType = baseInfo[@"taobaoTaskParams"][@"deliveryId"] ?: baseInfo[@"taobaoTaskParams"][@"implId"] ?: @"";
        }
    }
    
    // 1. 优先从文案中动态正则扫描明确秒数要求 (如 "15s", "15秒", "30秒", "5秒", "10秒" 等)
    NSMutableArray<NSString *> *textCandidates = [NSMutableArray array];
    if (taskTitle.length) [textCandidates addObject:taskTitle];
    if ([bizInfo isKindOfClass:NSDictionary.class]) {
        if ([bizInfo[@"taskContent"] isKindOfClass:NSString.class]) [textCandidates addObject:bizInfo[@"taskContent"]];
        if ([bizInfo[@"taskDesc"] isKindOfClass:NSString.class]) [textCandidates addObject:bizInfo[@"taskDesc"]];
        if ([bizInfo[@"subTitle"] isKindOfClass:NSString.class]) [textCandidates addObject:bizInfo[@"subTitle"]];
        if ([bizInfo[@"desc"] isKindOfClass:NSString.class]) [textCandidates addObject:bizInfo[@"desc"]];
        if ([bizInfo[@"awardTitle"] isKindOfClass:NSString.class]) [textCandidates addObject:bizInfo[@"awardTitle"]];
    }
    if ([baseInfo isKindOfClass:NSDictionary.class] && [baseInfo[@"taskDisplayConfig"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *disp = baseInfo[@"taskDisplayConfig"];
        if ([disp[@"desc"] isKindOfClass:NSString.class]) [textCandidates addObject:disp[@"desc"]];
        if ([disp[@"title"] isKindOfClass:NSString.class]) [textCandidates addObject:disp[@"title"]];
    }
    
    static NSRegularExpression *timeRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        timeRegex = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,3})\\s*(?:秒|s|S)" options:0 error:nil];
    });
    
    for (NSString *text in textCandidates) {
        if (!text.length) continue;
        NSTextCheckingResult *match = [timeRegex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
        if (match && match.numberOfRanges > 1) {
            NSString *numStr = [text substringWithRange:[match rangeAtIndex:1]];
            NSInteger sec = [numStr integerValue];
            if (sec > 0 && sec <= 120) {
                return sec;
            }
        }
        if ([text containsString:@"1分钟"] || [text containsString:@"一分钟"]) {
            return 60;
        }
    }
    
    // 2. 检查结构化秒数字段
    if ([bizInfo isKindOfClass:NSDictionary.class]) {
        if (bizInfo[@"browseSeconds"] && [bizInfo[@"browseSeconds"] integerValue] > 0) {
            return [bizInfo[@"browseSeconds"] integerValue];
        }
        if (bizInfo[@"browseTime"] && [bizInfo[@"browseTime"] integerValue] > 0) {
            return [bizInfo[@"browseTime"] integerValue];
        }
        if (bizInfo[@"staySeconds"] && [bizInfo[@"staySeconds"] integerValue] > 0) {
            return [bizInfo[@"staySeconds"] integerValue];
        }
        if (bizInfo[@"stayTime"] && [bizInfo[@"stayTime"] integerValue] > 0) {
            return [bizInfo[@"stayTime"] integerValue];
        }
        if (bizInfo[@"duration"] && [bizInfo[@"duration"] integerValue] > 0) {
            return [bizInfo[@"duration"] integerValue];
        }
    }
    if ([baseInfo isKindOfClass:NSDictionary.class]) {
        if (baseInfo[@"browseSeconds"] && [baseInfo[@"browseSeconds"] integerValue] > 0) {
            return [baseInfo[@"browseSeconds"] integerValue];
        }
    }
    
    // 3. 检查小游戏多阶段浮球配置 miniGameMultiVisitFloatBallConfigList (如保卫向日葵、寻道大千等多阶段浮球)
    id prodParam = baseInfo[@"prodPlayParam"] ?: bizInfo[@"prodPlayParam"];
    NSDictionary *prodDict = nil;
    if ([prodParam isKindOfClass:NSString.class]) {
        prodDict = [NSJSONSerialization JSONObjectWithData:[(NSString *)prodParam dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    } else if ([prodParam isKindOfClass:NSDictionary.class]) {
        prodDict = prodParam;
    }
    
    NSInteger rTimes = 0;
    if ([baseInfo[@"taskRights"] isKindOfClass:NSDictionary.class]) {
        rTimes = [baseInfo[@"taskRights"][@"rightsTimes"] integerValue];
    }
    if (rTimes <= 0 && baseInfo[@"rightsTimes"]) {
        rTimes = [baseInfo[@"rightsTimes"] integerValue];
    }
    
    if ([prodDict isKindOfClass:NSDictionary.class]) {
        NSArray *configList = prodDict[@"miniGameMultiVisitFloatBallConfigList"];
        if ([configList isKindOfClass:NSArray.class] && configList.count > 0) {
            NSInteger idx = rTimes;
            if (idx < 0) idx = 0;
            if (idx >= configList.count) idx = configList.count - 1;
            NSDictionary *stageConfig = configList[idx];
            if ([stageConfig isKindOfClass:NSDictionary.class] && stageConfig[@"timeCount"]) {
                NSInteger sec = [stageConfig[@"timeCount"] integerValue];
                if (sec > 0) {
                    return (sec > 65) ? 65 : sec;
                }
            }
        }
    }
    
    // 4. 检查常规浮球 floatBallConfig 中的 floatBallDuration
    id fbCfg = bizInfo[@"floatBallConfig"] ?: baseInfo[@"floatBallConfig"];
    if ([fbCfg isKindOfClass:NSDictionary.class]) {
        NSInteger dur = [fbCfg[@"floatBallDuration"] integerValue];
        if (dur > 0) {
            return (dur > 65) ? 65 : dur;
        }
    }
    
    // 5. 农场乐园小游戏多阶段浮球任务（如保卫向日葵、寻道大千等）按轮次默认阶梯倒计时
    NSString *upperType = taskType.uppercaseString;
    BOOL isFloatBallGame = [upperType containsString:@"FLOATBALL"] || [upperType containsString:@"NCLY"] ||
                           [[baseInfo objectForKey:@"actionType"] isEqualToString:@"MULTI_STAGE"];
    if (isFloatBallGame) {
        if (rTimes <= 2) {
            return 15;
        } else if (rTimes == 3) {
            return 30;
        } else if (rTimes >= 4 && rTimes <= 6) {
            return 60;
        } else if (rTimes >= 7) {
            return 65;
        }
        return 15;
    }
    
    // 6. 游戏类任务明确指定时长：用户明确指定“我的花园世界”需浏览30秒；玩游戏/小游戏类任务若无正则秒数默认30秒
    if ([title containsString:@"花园世界"] || [title containsString:@"我的花园世界"]) {
        return 30;
    }
    if ([title containsString:@"玩游戏"] || [title containsString:@"小游戏"] || [taskType containsString:@"GAME"]) {
        return 30;
    }
    if ([title containsString:@"向僵尸开炮"] || [taskType containsString:@"JSKP"]) {
        return 15;
    }
    
    // 7. 淘宝/导流外链任务明确需要静默加载并触发前端 mtop 鉴权，保留 6 秒确保后台脚本执行完毕
    NSString *upperTitle = [title uppercaseString];
    if ([upperType containsString:@"TAOBAO"] || [upperType containsString:@"TB_"] || [upperType containsString:@"TB"] || [upperTitle containsString:@"淘宝"] || [upperTitle containsString:@"去淘宝"] || [upperType containsString:@"QIANDAO"] || [upperTitle containsString:@"签到领红包"]) {
        return 6;
    }
    if ([upperTitle containsString:@"科普"] || [upperTitle containsString:@"看视频"] || [upperTitle containsString:@"科普视频"] || [upperTitle containsString:@"巡护攻略"]) {
        return 5;
    }
    if ([title containsString:@"惊喜市集"] || [upperType containsString:@"JINGXI"]) {
        return 15;
    }
    if ([upperType containsString:@"XIANYU"] || [upperType containsString:@"BBNC"] || [upperType containsString:@"SHENQIYUTANG"] || [upperType containsString:@"SQYT"] || [upperType containsString:@"XLIGHT"] || [upperTitle containsString:@"UC"] || [upperTitle containsString:@"芭芭农场"] || [upperTitle containsString:@"施肥"] || [upperTitle containsString:@"闲置"] || [upperTitle containsString:@"闲鱼"] || [upperTitle containsString:@"循环"] || [upperTitle containsString:@"市集"] || [upperTitle containsString:@"集市"] || [upperTitle containsString:@"鱼塘"] || [upperTitle containsString:@"逛一逛"] || [upperTitle containsString:@"去看看"]) {
        return 2;
    }
    
    // 8. 常规即时任务（如签到、领取等）：直接 0 秒秒做
    return 0;
}

-(void)handleVitalityTaskListResponse:(id)args {
    if ((!self.enableAutoRewardTasks && !self.enableAutoOceanTasks && !self.enableAutoAIFish && !self.enableAutoDodoTasks && !self.enableAutoFarmTasks && !self.enableAutoPatrolNew) || ![args isKindOfClass:NSDictionary.class]) return;
    if ([AntForestManager isManorResponse:args]) return;
    @try {
        initDailyTaskCache();
        NSDictionary *data = args;
        if (data[@"resData"] && [data[@"resData"] isKindOfClass:NSDictionary.class]) {
            data = data[@"resData"];
        }
        
        // 检查是否有任务执行结果回包：只有在领取奖励（receiveTaskAward）成功或任务已完结时才记为已完成
        NSString *resCode = [NSString stringWithFormat:@"%@", data[@"code"] ?: (data[@"resultCode"] ?: @"")];
        NSString *resDesc = [NSString stringWithFormat:@"%@", data[@"desc"] ?: (data[@"resultDesc"] ?: @"")];
        NSString *errMsg = [NSString stringWithFormat:@"%@", data[@"errorMessage"] ?: @""];
        NSString *opType = [NSString stringWithFormat:@"%@", (args[@"operationType"] ?: data[@"operationType"]) ?: (self.lastRpcOperationType ?: @"")];
        id rawDataVal = args[@"data"] ?: data[@"data"];
        NSString *signDateStr = [rawDataVal isKindOfClass:NSString.class] ? (NSString *)rawDataVal : nil;
        BOOL isSignDate = (signDateStr.length >= 8 && signDateStr.length <= 15 && [signDateStr containsString:@"-"]);
        BOOL isAntiepSignOp = [opType containsString:@"antiep.sign"] || [opType isEqualToString:@"com.alipay.antiep.sign"];
        BOOL hasSignModel = (data[@"signModel"] != nil || args[@"signModel"] != nil);
        BOOL isSignResp = (isAntiepSignOp && isSignDate) || (isAntiepSignOp && (data[@"continuousCount"] || args[@"continuousCount"]));
        NSDictionary *finishVO = [data[@"finishAwardResultVO"] isKindOfClass:NSDictionary.class] ? data[@"finishAwardResultVO"] : ([data[@"finishVO"] isKindOfClass:NSDictionary.class] ? data[@"finishVO"] : nil);
        NSDictionary *receiveVO = [data[@"receiveAwardResultVO"] isKindOfClass:NSDictionary.class] ? data[@"receiveAwardResultVO"] : ([data[@"awardResultVO"] isKindOfClass:NSDictionary.class] ? data[@"awardResultVO"] : nil);
        BOOL finishHasNoNextStage = ([finishVO isKindOfClass:NSDictionary.class] && finishVO[@"hasNextStage"] && ![finishVO[@"hasNextStage"] boolValue]);
        NSString *respTaskType = [NSString stringWithFormat:@"%@", finishVO[@"taskType"] ?: (receiveVO[@"taskType"] ?: (data[@"taskType"] ?: (args[@"taskType"] ?: @"")))];
        NSString *respSceneCode = [NSString stringWithFormat:@"%@", finishVO[@"sceneCode"] ?: (receiveVO[@"sceneCode"] ?: (data[@"sceneCode"] ?: (args[@"sceneCode"] ?: @"")))];
        NSString *resolvedKey = (respTaskType.length && respSceneCode.length) ? [NSString stringWithFormat:@"%@:%@", respSceneCode, respTaskType] : gCurrentExecutingTaskKey;
        
        // 缓存森林寻宝 activityId（用于活力值兑换机会 exchangeTimesFromTaskopengreen）
        NSDictionary *drawActivity = [data[@"drawActivity"] isKindOfClass:NSDictionary.class] ? data[@"drawActivity"] : nil;
        if (drawActivity) {
            NSString *actId = [drawActivity[@"activityId"] isKindOfClass:NSString.class] ? drawActivity[@"activityId"] : @"";
            NSString *actScene = [drawActivity[@"sceneCode"] isKindOfClass:NSString.class] ? drawActivity[@"sceneCode"] : @"";
            if (actId.length) {
                if ([actScene containsString:@"ACTIVITY"]) {
                    sActivityDrawActivityId = [actId copy];
                } else {
                    sNormalDrawActivityId = [actId copy];
                }
            }
        }
        // 识别神奇物种 homePage / collect 回包：自动消耗每日免费抽卡机会（周一至周五 1 次，周六日 2 次）
        NSDictionary *dodoInner = [data[@"data"] isKindOfClass:NSDictionary.class] ? data[@"data"] : ([args[@"data"] isKindOfClass:NSDictionary.class] ? args[@"data"] : nil);
        if (dodoInner && self.enableAutoDodoTasks && isWithinTaskActiveHours()) {
            NSArray *dodoLimits = [dodoInner[@"limit"] isKindOfClass:NSArray.class] ? dodoInner[@"limit"] : nil;
            if (dodoLimits.count) {
                NSInteger leftFreeQuota = 0;
                BOOL foundDailyCollect = NO;
                for (id limObj in dodoLimits) {
                    if (![limObj isKindOfClass:NSDictionary.class]) continue;
                    if ([limObj[@"actionCode"] isEqualToString:@"DAILY_COLLECT"]) {
                        foundDailyCollect = YES;
                        leftFreeQuota = [limObj[@"leftFreeQuota"] integerValue];
                        break;
                    }
                }
                if (foundDailyCollect) {
                    NSString *todayStr = getCurrentDateString();
                    static NSTimeInterval sLastDodoCollectBatchTime = 0;
                    NSTimeInterval nowDodo = [[NSDate date] timeIntervalSince1970];
                    if (leftFreeQuota > 0 && (nowDodo - sLastDodoCollectBatchTime >= 30.0)) {
                        sLastDodoCollectBatchTime = nowDodo;
                        NSInteger drawCount = MIN(leftFreeQuota, 5);
                        PSDJsBridge *dodoBridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
                        if (dodoBridge) {
                            [self recordStage:[NSString stringWithFormat:@"神奇物种：检测到今日剩余 %ld 次免费抽卡机会，正在后台自动抽卡...", (long)drawCount]];
                            NSString *urlDodo = self.dodoH5Url ?: [self effectiveUrlForBridge:dodoBridge] ?: [self effectiveUrlForSceneCode:@"ANTDODO_TASK"];
                            for (NSInteger i = 0; i < drawCount; i++) {
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.6 + i * 1.6) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    NSString *tsD = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                                    NSString *argCollect = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antdodo.rpc.h5.collect\",\"showError\":false,\"showLoading\":false,\"requestData\":[{}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", tsD, [AntForestManager getNumberRandom:15]];
                                    [self safeFlushBridge:dodoBridge message:argCollect url:urlDodo];
                                });
                            }
                            sHasPerformedWorkInCurrentVitalityRound = YES;
                        }
                    } else if (leftFreeQuota == 0 && ![sDodoCollectDoneDate isEqualToString:todayStr]) {
                        sDodoCollectDoneDate = todayStr;
                        [self recordStage:@"神奇物种：今日免费抽卡机会已全部用完"];
                    }
                }
            }
            NSDictionary *dodoAnimal = [dodoInner[@"animal"] isKindOfClass:NSDictionary.class] ? dodoInner[@"animal"] : nil;
            if (dodoAnimal && !dodoInner[@"animalBook"]) {
                NSString *animalName = [dodoAnimal[@"name"] isKindOfClass:NSString.class] ? dodoAnimal[@"name"] : @"未知物种";
                NSString *ecosystem = [dodoAnimal[@"ecosystem"] isKindOfClass:NSString.class] ? dodoAnimal[@"ecosystem"] : @"";
                if (ecosystem.length) {
                    [self recordStage:[NSString stringWithFormat:@"神奇物种：免费抽卡成功，获得【%@】（%@）", animalName, ecosystem]];
                } else {
                    [self recordStage:[NSString stringWithFormat:@"神奇物种：免费抽卡成功，获得【%@】", animalName]];
                }
                // 若账号已灰度 V2 刮刮卡且新卡待刮，自动刮开领取能量
                NSDictionary *collectDetail = [dodoInner[@"collectDetail"] isKindOfClass:NSDictionary.class] ? dodoInner[@"collectDetail"] : nil;
                NSArray *cardList = [collectDetail[@"cardList"] isKindOfClass:NSArray.class] ? collectDetail[@"cardList"] : nil;
                NSString *animalId = [dodoAnimal[@"animalId"] isKindOfClass:NSString.class] ? dodoAnimal[@"animalId"] : @"";
                NSString *bookId = [dodoAnimal[@"bookId"] isKindOfClass:NSString.class] ? dodoAnimal[@"bookId"] : @"";
                if (cardList.count && animalId.length && bookId.length) {
                    PSDJsBridge *dodoBridge = self.dodoBridge ?: self.rewardTaskBridge ?: self.jsBridge;
                    NSString *urlDodo = self.dodoH5Url ?: [self effectiveUrlForBridge:dodoBridge] ?: [self effectiveUrlForSceneCode:@"ANTDODO_TASK"];
                    for (id cardObj in cardList) {
                        if (![cardObj isKindOfClass:NSDictionary.class]) continue;
                        if ([cardObj[@"scratchable"] boolValue] && ![cardObj[@"scratched"] boolValue]) {
                            NSString *cardInstanceId = [cardObj[@"cardInstanceId"] isKindOfClass:NSString.class] ? cardObj[@"cardInstanceId"] : @"";
                            if (cardInstanceId.length && dodoBridge) {
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    NSString *tsS = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                                    NSString *argScratch = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antdodo.rpc.h5.scratchCard\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalId\":\"%@\",\"bookId\":\"%@\",\"cardInstanceId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", animalId, bookId, cardInstanceId, tsS, [AntForestManager getNumberRandom:15]];
                                    [self safeFlushBridge:dodoBridge message:argScratch url:urlDodo];
                                });
                            }
                        }
                    }
                }
            }
        }
        
        // 识别森林寻宝活力值兑换成功回包：{"code":"100000000","success":true,"times":1,"desc":"处理成功"}
        if ([data[@"success"] boolValue] && data[@"times"] && [data[@"times"] integerValue] > 0 && !data[@"taskInfoList"] && !data[@"drawPrizes"]) {
            NSInteger gainedTimes = [data[@"times"] integerValue];
            [self recordStage:[NSString stringWithFormat:@"森林寻宝：已兑换“消耗活力值得机会”，获得抽奖次数 +%ld", (long)gainedTimes]];
            sHasPerformedWorkInCurrentVitalityRound = YES;
        }
        
        // 识别绿洲乐园游戏宝箱可开次数（queryGameList 回包），有次数时自动批量开启（drawGameCenterAward）
        NSDictionary *drawRights = [data[@"gameCenterDrawRights"] isKindOfClass:NSDictionary.class] ? data[@"gameCenterDrawRights"] : ([args[@"gameCenterDrawRights"] isKindOfClass:NSDictionary.class] ? args[@"gameCenterDrawRights"] : nil);
        if (drawRights && self.enableAutoRewardTasks && isWithinTaskActiveHours()) {
            NSInteger perTime = [drawRights[@"quotaPerTime"] integerValue];
            if (perTime <= 0) perTime = 100;
            NSInteger canUseCount = [drawRights[@"quotaCanUse"] integerValue] / perTime;
            static NSTimeInterval sLastGameChestDrawTime = 0;
            NSTimeInterval nowChest = [[NSDate date] timeIntervalSince1970];
            if (canUseCount > 0 && (nowChest - sLastGameChestDrawTime >= 15.0)) {
                sLastGameChestDrawTime = nowChest;
                NSInteger batchCnt = MIN(canUseCount, 10);
                PSDJsBridge *chestBridge = self.rewardTaskBridge ?: self.jsBridge;
                if (chestBridge) {
                    NSString *tsChest = [NSString stringWithFormat:@"%ld", (long)(nowChest * 1000)];
                    NSString *argDrawChest = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.charitygamecenter.drawGameCenterAward\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"batchDrawCount\":%ld,\"bizType\":\"ANTFOREST\",\"requestType\":\"RPC\",\"sceneCode\":\"ANTFOREST\",\"source\":\"leyuan\",\"version\":\"12.12.30.6000\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", (long)batchCnt, tsChest, [AntForestManager getNumberRandom:15]];
                    NSString *urlHome = [self effectiveUrlForBridge:chestBridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
                    [self recordStage:[NSString stringWithFormat:@"绿洲乐园：检测到 %ld 个可开启游戏宝箱，正在批量开奖...", (long)batchCnt]];
                    [self safeFlushBridge:chestBridge message:argDrawChest url:urlHome];
                }
            }
        }
        NSArray *chestAwards = [data[@"gameCenterDrawAwardList"] isKindOfClass:NSArray.class] ? data[@"gameCenterDrawAwardList"] : ([args[@"gameCenterDrawAwardList"] isKindOfClass:NSArray.class] ? args[@"gameCenterDrawAwardList"] : nil);
        if (chestAwards.count > 0) {
            NSInteger totalChestEnergy = 0;
            for (NSDictionary *aw in chestAwards) {
                if (![aw isKindOfClass:NSDictionary.class]) continue;
                NSString *awType = [aw[@"awardType"] isKindOfClass:NSString.class] ? aw[@"awardType"] : @"";
                if ([awType.uppercaseString containsString:@"ENERGY"]) {
                    totalChestEnergy += [aw[@"awardCount"] integerValue];
                }
            }
            if (totalChestEnergy > 0) {
                [self recordStage:[NSString stringWithFormat:@"绿洲乐园：游戏宝箱开奖完成，获得 %ldg 能量（共 %lu 项奖励）", (long)totalChestEnergy, (unsigned long)chestAwards.count]];
            } else {
                [self recordStage:[NSString stringWithFormat:@"绿洲乐园：游戏宝箱开奖完成，共获得 %lu 项奖励", (unsigned long)chestAwards.count]];
            }
        }
        
        // 新版保护地首页自动掷骰子与事件确认（支持在森林首页直接执行）
        if (self.enableAutoPatrolNew && isWithinTaskActiveHours() && (data[@"totalDiceCount"] != nil || data[@"eventInfo"] != nil || data[@"eventResult"] != nil)) {
            // 动态记住用户当前所在保护地区域码（如 yushudongzhongbaohudi / hongshandongwuyuan）
            NSString *detectedRegion = nil;
            if ([data[@"currentRegionCode"] isKindOfClass:NSString.class] && [data[@"currentRegionCode"] length]) {
                detectedRegion = data[@"currentRegionCode"];
            } else if ([data[@"regionCode"] isKindOfClass:NSString.class] && [data[@"regionCode"] length]) {
                detectedRegion = data[@"regionCode"];
            } else if ([data[@"currentRegion"] isKindOfClass:NSDictionary.class] && [data[@"currentRegion"][@"regionCode"] isKindOfClass:NSString.class]) {
                detectedRegion = data[@"currentRegion"][@"regionCode"];
            } else if ([data[@"regionInfo"] isKindOfClass:NSDictionary.class] && [data[@"regionInfo"][@"regionCode"] isKindOfClass:NSString.class]) {
                detectedRegion = data[@"regionInfo"][@"regionCode"];
            }
            if (detectedRegion.length) {
                [[NSUserDefaults standardUserDefaults] setObject:detectedRegion forKey:@"lastMonopolyRegionCode"];
            }
            PSDJsBridge *monoBridge = self.monopolyBridge ?: self.jsBridge;
            NSString *monoUrl = self.monopolyH5Url ?: [self effectiveUrlForBridge:monoBridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
            if ([data[@"eventResult"] isKindOfClass:NSArray.class]) {
                NSInteger evEnergy = 0;
                for (NSDictionary *er in (NSArray *)data[@"eventResult"]) {
                    if (![er isKindOfClass:NSDictionary.class]) continue;
                    NSDictionary *td = [er[@"triggerData"] isKindOfClass:NSDictionary.class] ? er[@"triggerData"] : nil;
                    evEnergy += [td[@"energy"] integerValue];
                }
                if (evEnergy > 0) {
                    [self recordStage:[NSString stringWithFormat:@"新版保护地：掷骰事件领取 %ldg 能量", (long)evEnergy]];
                }
            }
            NSDictionary *eventInfo = [data[@"eventInfo"] isKindOfClass:NSDictionary.class] ? data[@"eventInfo"] : nil;
            static NSMutableSet<NSString *> *sConfirmedMonoEvents = nil;
            static NSInteger sMonoRollsInCycle = 0;
            static NSTimeInterval sLastMonoRollAt = 0;
            if (!sConfirmedMonoEvents) sConfirmedMonoEvents = [NSMutableSet set];
            NSTimeInterval nowMono = [[NSDate date] timeIntervalSince1970];
            if (nowMono - sLastMonoRollAt > 120.0) sMonoRollsInCycle = 0;
            
            if (monoBridge && eventInfo && [eventInfo[@"needConfirm"] boolValue]) {
                NSString *evId = [eventInfo[@"eventId"] isKindOfClass:NSString.class] ? eventInfo[@"eventId"] : @"";
                NSString *evType = [eventInfo[@"eventType"] isKindOfClass:NSString.class] ? eventInfo[@"eventType"] : @"";
                NSDictionary *disp = [eventInfo[@"displayInfo"] isKindOfClass:NSDictionary.class] ? eventInfo[@"displayInfo"] : nil;
                NSString *flowType = [disp[@"flowType"] isKindOfClass:NSString.class] ? disp[@"flowType"] : @"";
                NSString *actionKey = [evType isEqualToString:@"CHARITY"] ? @"confirm" : ([evType isEqualToString:@"SPECIAL"] ? @"skip" : nil);
                if (evId.length && actionKey.length && [flowType isEqualToString:@"SINGLE_ACTION_CONFIRM"] && ![sConfirmedMonoEvents containsObject:evId]) {
                    [sConfirmedMonoEvents addObject:evId];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSString *tsEv = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                        NSString *argConfirm = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.eventConfirm\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"monopoly_home_animal\",\"uniqueId\":\"%@\",\"eventId\":\"%@\",\"status\":\"CONFIRMED\",\"decisionData\":{\"actionKey\":\"%@\",\"source\":\"ROLL_DICE_STEP\"}}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", [AntForestManager getNumberRandom:16], evId, actionKey, tsEv, [AntForestManager getNumberRandom:15]];
                        [self safeFlushBridge:monoBridge message:argConfirm url:monoUrl];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            NSString *tsRe = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                            NSString *argRe = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.queryMonopolyEntryInfo\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"monopoly_home_animal\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", [AntForestManager getNumberRandom:16], tsRe, [AntForestManager getNumberRandom:15]];
                            [self safeFlushBridge:monoBridge message:argRe url:monoUrl];
                        });
                    });
                }
            } else if (monoBridge && data[@"totalDiceCount"] != nil && [data[@"totalDiceCount"] integerValue] > 0 && sMonoRollsInCycle < 20 && (nowMono - sLastMonoRollAt >= 1.4)) {
                NSInteger remainDice = [data[@"totalDiceCount"] integerValue];
                sMonoRollsInCycle++;
                sLastMonoRollAt = nowMono;
                [self recordStage:[NSString stringWithFormat:@"新版保护地：自动掷骰子巡护（当前剩余 %ld 次）", (long)remainDice]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *tsRoll = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSString *argRoll = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antisle.monopoly.h5.rollDice\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"monopoly_home_animal\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", [AntForestManager getNumberRandom:16], tsRoll, [AntForestManager getNumberRandom:15]];
                    [self safeFlushBridge:monoBridge message:argRoll url:monoUrl];
                });
            }
        }
        
        // AI摸鱼首页后台全链路自动化（homepage / touchfish / rescueFish / 收被赞气泡 / 心动小鱼点赞赚能量）
        BOOL isAIFishPayload = (data[@"myFish"] != nil || data[@"touchRewardList"] != nil || data[@"fishList"] != nil || data[@"graffitiExpireTime"] != nil || data[@"appraiseRewardRemainNum"] != nil || data[@"appraiseRewardList"] != nil || [opType containsString:@"antaifish.h5."]);
        if (self.enableAutoAIFish && isWithinTaskActiveHours() && isAIFishPayload) {
            PSDJsBridge *fishBridge = self.aiFishBridge ?: self.rewardTaskBridge ?: self.jsBridge;
            NSString *fishUrl = self.aiFishH5Url ?: [self effectiveUrlForBridge:fishBridge] ?: [self effectiveUrlForSceneCode:@"ANTAIFISH"];
            static NSInteger sAIFishTouchesInCycle = 0;
            static NSTimeInterval sLastAIFishTouchAt = 0;
            static NSTimeInterval sAIFishExhaustedUntil = 0;
            static NSTimeInterval sLastAIFishRescueAt = 0;
            static NSTimeInterval sLastAIFishBubbleAt = 0;
            static NSTimeInterval sLastAIFishLikeBatchAt = 0;
            NSTimeInterval nowFish = [[NSDate date] timeIntervalSince1970];
            if (nowFish - sLastAIFishTouchAt > 180.0) sAIFishTouchesInCycle = 0;
            
            // A. 心动小鱼点赞结果回包（fishAppraise）
            if (data[@"appraiseRewardList"] != nil || [opType containsString:@"fishAppraise"]) {
                NSArray *likeRewards = [data[@"appraiseRewardList"] isKindOfClass:NSArray.class] ? data[@"appraiseRewardList"] : nil;
                NSInteger likeEnergy = 0;
                for (NSDictionary *rw in likeRewards) {
                    if (![rw isKindOfClass:NSDictionary.class]) continue;
                    NSDictionary *ext = [rw[@"extInfo"] isKindOfClass:NSDictionary.class] ? rw[@"extInfo"] : nil;
                    NSDictionary *popup = [ext[@"popup"] isKindOfClass:NSDictionary.class] ? ext[@"popup"] : nil;
                    likeEnergy += [popup[@"rightsNums"] integerValue];
                }
                if (likeEnergy > 0) {
                    [self recordStage:[NSString stringWithFormat:@"AI摸鱼：心动小鱼点赞获得 %ldg 绿色能量", (long)likeEnergy]];
                }
                if ((data[@"appraiseRewardRemainNum"] != nil && [data[@"appraiseRewardRemainNum"] integerValue] <= 0) || (likeRewards != nil && likeEnergy == 0)) {
                    @synchronized(self) {
                        [gDailyCompletedTasks addObject:@"AIFISH_LIKE_LIMIT"];
                        saveDailyTaskCache();
                    }
                    [self recordStage:@"AI摸鱼：今日心动小鱼点赞奖励已达上限"];
                }
            }
            
            // B. 心动小鱼可点赞列表回包（queryNeedAppraiseFishList：通过 appraiseRewardRemainNum 或 fishList[].appraiseVO 识别）
            NSArray *appraiseCandidateList = [data[@"fishList"] isKindOfClass:NSArray.class] ? (NSArray *)data[@"fishList"] : nil;
            BOOL isAppraiseListResp = (data[@"appraiseRewardRemainNum"] != nil) ||
                                      (appraiseCandidateList.count > 0 && [appraiseCandidateList.firstObject isKindOfClass:NSDictionary.class] && appraiseCandidateList.firstObject[@"appraiseVO"] != nil);
            if (fishBridge && isAppraiseListResp && appraiseCandidateList.count > 0 && ![gDailyCompletedTasks containsObject:@"AIFISH_LIKE_LIMIT"]) {
                NSInteger remainLikes = (data[@"appraiseRewardRemainNum"] != nil) ? [data[@"appraiseRewardRemainNum"] integerValue] : 10;
                if (remainLikes <= 0) {
                    @synchronized(self) {
                        [gDailyCompletedTasks addObject:@"AIFISH_LIKE_LIMIT"];
                        saveDailyTaskCache();
                    }
                    [self recordStage:@"AI摸鱼：今日心动小鱼点赞奖励已达上限"];
                } else if (nowFish - sLastAIFishLikeBatchAt >= 60.0) {
                    sLastAIFishLikeBatchAt = nowFish;
                    NSArray *appraiseFish = appraiseCandidateList;
                    NSInteger scheduledLikes = 0;
                    for (NSDictionary *fItem in appraiseFish) {
                        if (scheduledLikes >= MIN(remainLikes, 10)) break;
                        if (![fItem isKindOfClass:NSDictionary.class]) continue;
                        NSDictionary *aVO = [fItem[@"appraiseVO"] isKindOfClass:NSDictionary.class] ? fItem[@"appraiseVO"] : nil;
                        if (![aVO[@"canAppraise"] boolValue]) continue;
                        NSString *imgId = [fItem[@"imageId"] isKindOfClass:NSString.class] ? fItem[@"imageId"] : @"";
                        NSString *seasonId = [fItem[@"seasonId"] isKindOfClass:NSString.class] ? fItem[@"seasonId"] : @"";
                        NSString *recvUid = [aVO[@"receiveAppraiseUserId"] isKindOfClass:NSString.class] ? aVO[@"receiveAppraiseUserId"] : ([fItem[@"userId"] isKindOfClass:NSString.class] ? fItem[@"userId"] : @"");
                        if (!imgId.length || !seasonId.length || !recvUid.length) continue;
                        double delayL = 1.2 * (scheduledLikes + 1);
                        scheduledLikes++;
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delayL * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if ([gDailyCompletedTasks containsObject:@"AIFISH_LIKE_LIMIT"]) return;
                            NSString *tsL = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                            NSString *uidL = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                            NSString *argLike = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.fishAppraise\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"appraiseType\":\"LIKE\",\"imageId\":\"%@\",\"seasonId\":\"%@\",\"source\":\"ANT_OCEAN\",\"targetUserId\":\"%@\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", imgId, seasonId, recvUid, uidL, tsL, [AntForestManager getNumberRandom:15]];
                            [self safeFlushBridge:fishBridge message:argLike url:fishUrl];
                        });
                    }
                    if (scheduledLikes > 0) {
                        [self recordStage:[NSString stringWithFormat:@"AI摸鱼：发现 %ld 条可点赞心动小鱼，正在后台自动点赞赚能量...", (long)scheduledLikes]];
                    }
                }
            }
            
            // C. 收取小鱼被点赞的能量球（bubbleList 中 bizType == yubeizan）
            NSArray *fishBubbles = [data[@"bubbleList"] isKindOfClass:NSArray.class] ? data[@"bubbleList"] : nil;
            if (fishBridge && fishBubbles.count > 0 && (nowFish - sLastAIFishBubbleAt >= 60.0)) {
                NSMutableArray<NSString *> *yubeizanIds = [NSMutableArray array];
                for (NSDictionary *bb in fishBubbles) {
                    if (![bb isKindOfClass:NSDictionary.class]) continue;
                    if ([bb[@"bizType"] isEqualToString:@"yubeizan"] && bb[@"id"]) {
                        [yubeizanIds addObject:[NSString stringWithFormat:@"%@", bb[@"id"]]];
                    }
                }
                if (yubeizanIds.count > 0) {
                    sLastAIFishBubbleAt = nowFish;
                    NSDictionary *mf = [data[@"myFish"] isKindOfClass:NSDictionary.class] ? data[@"myFish"] : nil;
                    NSString *ownerUid = [mf[@"userId"] isKindOfClass:NSString.class] ? mf[@"userId"] : (self.myUserId ?: @"");
                    if (ownerUid.length) {
                        NSString *tsB = [NSString stringWithFormat:@"%ld", (long)(nowFish * 1000)];
                        NSString *uidB = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                        NSString *argCollectFish = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.collectEnergy\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizType\":\"yubeizan\",\"bubbleIds\":[%@],\"channel\":\"aifish\",\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\",\"userId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", [yubeizanIds componentsJoinedByString:@","], uidB, ownerUid, tsB, [AntForestManager getNumberRandom:15]];
                        [self recordStage:[NSString stringWithFormat:@"AI摸鱼：收取心动小鱼被点赞能量球（%lu 个）", (unsigned long)yubeizanIds.count]];
                        [self safeFlushBridge:fishBridge message:argCollectFish url:fishUrl];
                    }
                }
            }
            
            NSArray *touchRewards = [data[@"touchRewardList"] isKindOfClass:NSArray.class] ? data[@"touchRewardList"] : nil;
            if (touchRewards.count > 0) {
                NSInteger gainedFishEnergy = 0;
                for (NSDictionary *rw in touchRewards) {
                    if (![rw isKindOfClass:NSDictionary.class]) continue;
                    NSDictionary *ext = [rw[@"extInfo"] isKindOfClass:NSDictionary.class] ? rw[@"extInfo"] : nil;
                    NSDictionary *popup = [ext[@"popup"] isKindOfClass:NSDictionary.class] ? ext[@"popup"] : nil;
                    gainedFishEnergy += [popup[@"rightsNums"] integerValue];
                }
                if (gainedFishEnergy > 0) {
                    [self recordStage:[NSString stringWithFormat:@"AI摸鱼：后台自动摸鱼成功，获得 %ldg 绿色能量", (long)gainedFishEnergy]];
                } else {
                    [self recordStage:@"AI摸鱼：后台自动摸鱼成功，已领取摸鱼奖励"];
                }
            }
            
            // D. 自动寻回/解救小鱼（覆盖被抓 CAPTURED、被涂鸦 graffitiedFlag、以及 24 小时过期未寻回导致 remainTouchChance 为 0 的情况）
            NSDictionary *myFish = [data[@"myFish"] isKindOfClass:NSDictionary.class] ? data[@"myFish"] : nil;
            NSDictionary *interactVO = [myFish[@"interactVO"] isKindOfClass:NSDictionary.class] ? myFish[@"interactVO"] : nil;
            NSString *interactStatus = [interactVO[@"fishInteractStatus"] isKindOfClass:NSString.class] ? interactVO[@"fishInteractStatus"] : @"";
            NSString *fStatus = [data[@"fishStatus"] isKindOfClass:NSString.class] ? data[@"fishStatus"] : @"";
            
            // 若本次回包是 rescueFish 成功（寻回/解救成功），立即重置冷却并重新拉取 homepage 以触发全部剩余摸鱼次数
            if (fishBridge && [opType containsString:@"rescueFish"] && [data[@"success"] boolValue]) {
                sAIFishExhaustedUntil = 0;
                [self recordStage:@"AI摸鱼：已自动寻回/解救小鱼，正在重新拉取可用摸鱼次数..."];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *tsReFish = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSString *uidRe = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                    NSString *argReHome = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.homepage\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uidRe, tsReFish, [AntForestManager getNumberRandom:15]];
                    [self safeFlushBridge:fishBridge message:argReHome url:fishUrl];
                });
            }
            
            id rawRemainTouchPre = interactVO[@"remainTouchChance"] ?: myFish[@"remainTouchChance"] ?: data[@"remainTouchChance"] ?: data[@"touchChance"] ?: data[@"remainTouchCount"];
            BOOL isZeroChancePre = (rawRemainTouchPre != nil && [rawRemainTouchPre integerValue] <= 0);
            BOOL needRescue = [interactVO[@"graffitiedFlag"] boolValue] ||
                              [interactStatus isEqualToString:@"CAPTURED"] ||
                              [interactStatus.uppercaseString containsString:@"EXPIRE"] ||
                              [interactStatus.uppercaseString containsString:@"RESTORE"] ||
                              [fStatus.uppercaseString containsString:@"CAPTURED"] ||
                              [fStatus.uppercaseString containsString:@"GRAFFITI"] ||
                              [fStatus.uppercaseString containsString:@"EXPIRE"] ||
                              [fStatus.uppercaseString containsString:@"RESTORE"] ||
                              (myFish != nil && isZeroChancePre && sAIFishTouchesInCycle == 0);
            if (fishBridge && needRescue && ![opType containsString:@"rescueFish"] && (nowFish - sLastAIFishRescueAt >= 900.0)) {
                sLastAIFishRescueAt = nowFish;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *tsRescue = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSString *uidR = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                    NSString *argRescue = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.rescueFish\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uidR, tsRescue, [AntForestManager getNumberRandom:15]];
                    [self safeFlushBridge:fishBridge message:argRescue url:fishUrl];
                });
            }
            
            // E. 自动连摸（仅对 homepage / touchfish 回包触发，避免被 queryNeedAppraiseFishList 误触发）
            BOOL isTouchOrHomePayload = (myFish != nil || touchRewards.count > 0 || data[@"graffitiExpireTime"] != nil || [opType containsString:@"touchfish"] || [opType containsString:@"antaifish.h5.homepage"]);
            if (isTouchOrHomePayload) {
                BOOL touchFailed = ((data[@"success"] != nil && ![data[@"success"] boolValue]) && ![resCode isEqualToString:@"FISH_NOT_CAPTURED"]) ||
                                   [resCode containsString:@"NO_TOUCH"] || [resCode containsString:@"NO_CHANCE"] || [resCode containsString:@"LIMIT"] ||
                                   [resDesc containsString:@"次数不足"] || [resDesc containsString:@"用完"] || [resDesc containsString:@"没有摸鱼次数"] || [resDesc containsString:@"已达上限"];
                id rawRemainTouch = interactVO[@"remainTouchChance"] ?: myFish[@"remainTouchChance"] ?: data[@"remainTouchChance"] ?: data[@"touchChance"] ?: data[@"remainTouchCount"];
                if (rawRemainTouch != nil && [rawRemainTouch integerValue] > 0) {
                    sAIFishExhaustedUntil = 0;
                }
                BOOL hasExplicitZeroChance = (rawRemainTouch != nil && [rawRemainTouch integerValue] <= 0);
                if (touchFailed || hasExplicitZeroChance) {
                    sAIFishExhaustedUntil = nowFish + 900.0;
                    if (sAIFishTouchesInCycle > 0) {
                        [self recordStage:[NSString stringWithFormat:@"AI摸鱼：今日可用摸鱼次数已全部摸完（本轮共摸鱼 %ld 次）", (long)sAIFishTouchesInCycle]];
                        sAIFishTouchesInCycle = 0;
                    } else {
                        static NSTimeInterval sLastZeroTouchLogAt = 0;
                        if (nowFish - sLastZeroTouchLogAt >= 900.0) {
                            sLastZeroTouchLogAt = nowFish;
                            [self recordStage:@"AI摸鱼：已检查摸鱼状态，今日暂无可用摸鱼次数"];
                        }
                    }
                } else if (fishBridge && nowFish >= sAIFishExhaustedUntil && sAIFishTouchesInCycle < 20 && (nowFish - sLastAIFishTouchAt >= 1.8)) {
                    sAIFishTouchesInCycle++;
                    sLastAIFishTouchAt = nowFish;
                    [self recordStage:[NSString stringWithFormat:@"AI摸鱼：正在后台自动摸鱼（本轮第 %ld 次）...", (long)sAIFishTouchesInCycle]];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSString *tsTouch = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                        NSString *uidT = [NSString stringWithFormat:@"%@mql%@", [AntForestManager getNumberRandom:8], [AntForestManager getNumberRandom:4]];
                        NSString *argTouch = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antaifish.h5.touchfish\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_OCEAN\",\"uniqueId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", uidT, tsTouch, [AntForestManager getNumberRandom:15]];
                        [self safeFlushBridge:fishBridge message:argTouch url:fishUrl];
                    });
                }
            }
        }
        
        BOOL isTaskExecOp = ([opType containsString:@"finishTask"] || [opType containsString:@"receiveTaskAward"] || [opType containsString:@"applyTask"] || [opType containsString:@"exchangeVitality"] || [opType containsString:@"exchangeTimesFromTask"]) && ![opType containsString:@"listTask"] && ![opType containsString:@"query"];
        if (isTaskExecOp) {
            BOOL isSuccess = [resCode isEqualToString:@"100000000"] || [resCode isEqualToString:@"1000"] || [resCode isEqualToString:@"SUCCESS"] || [data[@"success"] boolValue] || [args[@"success"] boolValue] || [resDesc containsString:@"处理成功"] || [resDesc containsString:@"成功"];
            if (!isSuccess && ![resCode isEqualToString:@"400000040"] && resCode.length) {
                NSLog(@"[AntForestPort] 领奖励·执行回包：%@ (code=%@, desc=%@)", opType, resCode ?: @"-", resDesc ?: @"-");
            }
        }
        
        BOOL isRightsSuccess = [data[@"provideRightsSuccess"] boolValue] || [args[@"provideRightsSuccess"] boolValue] || [data[@"incAwardCount"] integerValue] > 0 || [args[@"incAwardCount"] integerValue] > 0 || (data[@"taskConfigResultVO"] != nil && [data[@"success"] boolValue]);
        BOOL hasExplicitTaskRespFields = (receiveVO != nil || finishVO != nil || isRightsSuccess || data[@"code"] != nil || args[@"code"] != nil);
        if (hasExplicitTaskRespFields && (receiveVO != nil || isRightsSuccess || [opType containsString:@"receiveTaskAward"] || [opType containsString:@"receive"] || [resDesc containsString:@"任务已完结"] || [resDesc containsString:@"已完结"] || [resDesc containsString:@"已领取"] || [resDesc containsString:@"无法重复领取"] || finishHasNoNextStage)) {
            if ([resCode isEqualToString:@"100000000"] || [resCode isEqualToString:@"1000"] || [resCode isEqualToString:@"400000030"] || [resCode isEqualToString:@"400000005"] || [resCode isEqualToString:@"400000012"] || [resCode isEqualToString:@"B000000008"] || [resCode isEqualToString:@"SUCCESS"] || [data[@"success"] boolValue] || [args[@"success"] boolValue] ||
                [resDesc containsString:@"处理成功"] || [resDesc containsString:@"成功"] || [resDesc containsString:@"超过上限"] || [resDesc containsString:@"无法重复领取"] || [resDesc containsString:@"已完结"] || [resDesc containsString:@"已领取"] || isRightsSuccess) {
                if ([self.lastRpcOperationType containsString:@"receiveTaskAward"] || [self.lastRpcOperationType containsString:@"finishTask"]) {
                    self.lastRpcOperationType = nil;
                }
                if (resolvedKey.length) {
                    BOOL shouldLogClaimSuccess = NO;
                    @synchronized(self) {
                        if (gCurrentExecutingTaskIsMultiStage && ![resDesc containsString:@"已完结"] && ![resDesc containsString:@"超过上限"] && !finishHasNoNextStage) {
                            // 多阶段任务本轮领奖成功，但未彻底做满全部次数，严禁锁入今日完成缓存，并主动移除
                            [gDailyCompletedTasks removeObject:resolvedKey];
                            shouldLogClaimSuccess = YES;
                        } else {
                            [gDailyCompletedTasks addObject:resolvedKey];
                            if (![gDailyLoggedClaimKeys containsObject:resolvedKey]) {
                                [gDailyLoggedClaimKeys addObject:resolvedKey];
                                shouldLogClaimSuccess = YES;
                            }
                        }
                        if (isRightsSuccess) {
                            [gVitalityTaskRetryCounts removeObjectForKey:resolvedKey];
                        }
                        saveDailyTaskCache();
                    }
                    if (shouldLogClaimSuccess) {
                        NSString *moduleTag = ([resolvedKey containsString:@"FARM"] || [resolvedKey containsString:@"ORCHARD"]) ? @"芭芭农场" : (([resolvedKey containsString:@"DRAW"] || [resolvedKey containsString:@"LOTTERY"]) ? @"森林寻宝" : (([resolvedKey containsString:@"MONOPOLY"] || [resolvedKey containsString:@"HSDWY"]) ? @"新版保护地" : (([resolvedKey containsString:@"RESCUE"] || [resolvedKey containsString:@"OCEAN"]) ? @"神奇海洋" : ([resolvedKey containsString:@"AIFISH"] ? @"AI摸鱼" : ([resolvedKey containsString:@"acc_task"] ? @"阶梯大奖" : @"领奖励")))));
                        if (isRightsSuccess) {
                            NSDictionary *tcVO = [data[@"taskConfigResultVO"] isKindOfClass:NSDictionary.class] ? data[@"taskConfigResultVO"] : ([args[@"taskConfigResultVO"] isKindOfClass:NSDictionary.class] ? args[@"taskConfigResultVO"] : nil);
                            NSString *awardType = tcVO[@"awardType"] ?: @"";
                            NSInteger count = [data[@"incAwardCount"] integerValue] ?: [args[@"incAwardCount"] integerValue];
                            if ([awardType isEqualToString:@"LUCKY_DRAW"] || [awardType containsString:@"DRAW"]) {
                                [self recordStage:[NSString stringWithFormat:@"%@：服务端已确认领取成功（获得 %ld 次抽奖机会）", moduleTag, (long)(count > 0 ? count : 1)]];
                            } else if ([moduleTag isEqualToString:@"阶梯大奖"] && count > 0) {
                                [self recordStage:[NSString stringWithFormat:@"阶梯大奖：已领取今日累计阶梯奖励（+%ld g 能量）", (long)count]];
                            } else if (gCurrentExecutingTaskTitle.length && ![gCurrentExecutingTaskTitle containsString:@"#"] && ![gCurrentExecutingTaskTitle hasPrefix:@"acc_"]) {
                                [self recordStage:[NSString stringWithFormat:@"%@：已领取“%@”奖励", moduleTag, gCurrentExecutingTaskTitle]];
                            } else {
                                [self recordStage:[NSString stringWithFormat:@"%@：服务端已确认领取成功", moduleTag]];
                            }
                        } else if (gCurrentExecutingTaskTitle.length && ![gCurrentExecutingTaskTitle containsString:@"#"] && ![gCurrentExecutingTaskTitle hasPrefix:@"acc_"]) {
                            [self recordStage:[NSString stringWithFormat:@"%@：已领取“%@”奖励", moduleTag, gCurrentExecutingTaskTitle]];
                        } else {
                            [self recordStage:[NSString stringWithFormat:@"%@：服务端已确认领取成功", moduleTag]];
                        }
                    }
                }
            }
        } else if (isAntiepSignOp || hasSignModel || isSignResp) {
            NSDictionary *signModel = [data[@"signModel"] isKindOfClass:NSDictionary.class] ? data[@"signModel"] : ([args[@"signModel"] isKindOfClass:NSDictionary.class] ? args[@"signModel"] : nil);
            BOOL isSigned = [signModel[@"signed"] boolValue];
            BOOL isExplicitFailure = [resCode isEqualToString:@"1400000004"] || [resDesc containsString:@"不存在"] || [resDesc containsString:@"失败"] || (data[@"success"] != nil && ![data[@"success"] boolValue]);
            // 严禁将非签到操作（如 queryCommonSign 查询回包中 signed: false 的数据）误判为签到成功！
            // 仅在明确为 antiep.sign 操作成功，或回包 signed 明确为 true 时，方判定为今日已签到
            BOOL isSuccessSign = !isExplicitFailure && (
                isSigned ||
                (isAntiepSignOp && ([resCode isEqualToString:@"100000000"] || [resCode isEqualToString:@"SUCCESS"])) ||
                ([resDesc containsString:@"已签到"]) ||
                (isAntiepSignOp && [resCode isEqualToString:@"100000000"] && (data[@"continuousCount"] || args[@"continuousCount"]))
            );
            if (isSuccessSign) {
                BOOL alreadySigned = NO;
                @synchronized(self) {
                    alreadySigned = [gDailyCompletedTasks containsObject:@"SIGN_TODAY"];
                    if (!alreadySigned) {
                        [gDailyCompletedTasks addObject:@"SIGN_TODAY"];
                        saveDailyTaskCache();
                    }
                }
                if ([self.lastRpcOperationType containsString:@"sign"]) {
                    self.lastRpcOperationType = nil;
                }
                if (!alreadySigned) {
                    NSInteger contCount = [data[@"continuousCount"] integerValue];
                    if (!contCount && [args[@"continuousCount"] respondsToSelector:@selector(integerValue)]) {
                        contCount = [args[@"continuousCount"] integerValue];
                    }
                    NSDictionary *signAward = [signModel[@"signAward"] isKindOfClass:NSDictionary.class] ? signModel[@"signAward"] : nil;
                    NSInteger awardCount = [signAward[@"count"] integerValue];
                    if (awardCount > 0 && contCount > 0) {
                        [self recordStage:[NSString stringWithFormat:@"领奖励：今日能量签到成功（获得 %ld g 能量，已连签 %ld 天），已重置并激活今日累计阶梯奖励", (long)awardCount, (long)contCount]];
                    } else if (awardCount > 0) {
                        [self recordStage:[NSString stringWithFormat:@"领奖励：今日能量签到成功（获得 %ld g 能量），已重置并激活今日累计阶梯奖励", (long)awardCount]];
                    } else {
                        [self recordStage:@"领奖励：今日能量签到成功，已重置并激活今日累计阶梯奖励"];
                    }
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self queryVitalityTaskListWithForce:YES];
                    });
                }
            } else if (signModel && !isSigned && !isAntiepSignOp) {
                // queryCommonSign 明确返回今日未签到，立即清除可能存在的本地误缓存，并提取 entityId 主动发起签到
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:@"SIGN_TODAY"]) {
                        [gDailyCompletedTasks removeObject:@"SIGN_TODAY"];
                        saveDailyTaskCache();
                    }
                }
                NSString *eid = [signModel[@"entityId"] isKindOfClass:NSString.class] ? signModel[@"entityId"] : ([signModel[@"signId"] isKindOfClass:NSString.class] ? signModel[@"signId"] : @"");
                NSString *sc = [signModel[@"sceneCode"] isKindOfClass:NSString.class] ? signModel[@"sceneCode"] : @"ANTFOREST_ENERGY_TASK_SIGN";
                [self recordStage:@"领奖励：检测到今日尚未签到，正在执行每日能量签到以激活阶梯大奖..."];
                [self signVitalityTask:eid sceneCode:sc];
            }
        } else if ([resCode isEqualToString:@"3000"] || [args[@"error"] integerValue] == 3000 || [data[@"error"] integerValue] == 3000 || [args[@"error"] integerValue] == 999) {
            BOOL isLegacyAntiepRpc = [opType hasPrefix:@"com.alipay.antiep."] && ![opType containsString:@"antieptask"];
            if (!isLegacyAntiepRpc) {
                static NSTimeInterval lastErrLogTime = 0;
                NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                if (now - lastErrLogTime > 4.0) {
                    lastErrLogTime = now;
                    NSLog(@"[AntForestPort] 任务中心：服务端提示开小差/繁忙（3000/999），已自动暂停当前重试防风控");
                }
            }
        } else if ([resCode isEqualToString:@"400000040"] || [resDesc containsString:@"不支持rpc调用"] || [resCode isEqualToString:@"400000001"] || [resDesc containsString:@"任务全局配置不存在"]) {
            BOOL isLegacyAntiepRpc = [opType hasPrefix:@"com.alipay.antiep."] && ![opType containsString:@"antieptask"];
            BOOL isDaoliuTaskKey = [resolvedKey.lowercaseString containsString:@"taobao"] || [resolvedKey.lowercaseString containsString:@"daoliu"] || [resolvedKey.lowercaseString containsString:@"tb_"] || [resolvedKey.lowercaseString containsString:@"uc"];
            if (isLegacyAntiepRpc || isDaoliuTaskKey) {
                // 旧版 antiep RPC 对导流/浏览/淘宝类任务不支持直接调用属于正常回包，已被 OpenGreen 覆盖，严禁误将任务加入失败黑名单
                return;
            }
            NSString *moduleTag = ([resolvedKey containsString:@"FARM"] || [resolvedKey containsString:@"ORCHARD"]) ? @"芭芭农场" : (([resolvedKey containsString:@"DRAW"] || [resolvedKey containsString:@"LOTTERY"]) ? @"森林寻宝" : (([resolvedKey containsString:@"MONOPOLY"] || [resolvedKey containsString:@"HSDWY"]) ? @"新版保护地" : (([resolvedKey containsString:@"RESCUE"] || [resolvedKey containsString:@"OCEAN"]) ? @"神奇海洋" : ([resolvedKey containsString:@"AIFISH"] ? @"AI摸鱼" : @"领奖励"))));
            BOOL alreadyFailed = NO;
            if (resolvedKey.length) {
                @synchronized(self) {
                    alreadyFailed = [gDailyFailedTasks containsObject:resolvedKey];
                    [gDailyFailedTasks addObject:resolvedKey];
                    [gVitalityTaskRetryCounts removeObjectForKey:resolvedKey];
                    [gFarmTaskRetryCounts removeObjectForKey:resolvedKey];
                    if (vitalityTaskQueue.count > 0) {
                        NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
                        for (NSUInteger qi = 0; qi < vitalityTaskQueue.count; qi++) {
                            NSDictionary *qItem = vitalityTaskQueue[qi];
                            NSString *qk = [NSString stringWithFormat:@"%@:%@", qItem[@"sceneCode"] ?: @"", qItem[@"taskType"] ?: @""];
                            if ([qk isEqualToString:resolvedKey]) {
                                [toRemove addIndex:qi];
                            }
                        }
                        if (toRemove.count > 0) {
                            [vitalityTaskQueue removeObjectsAtIndexes:toRemove];
                        }
                    }
                    saveDailyTaskCache();
                }
            }
            if (!alreadyFailed) {
                NSString *displayTitle = (gCurrentExecutingTaskTitle.length && ![gCurrentExecutingTaskTitle containsString:@"#"]) ? [NSString stringWithFormat:@"“%@”", gCurrentExecutingTaskTitle] : @"当前任务";
                [self recordStage:[NSString stringWithFormat:@"%@：%@需手动交互完成，已自动跳过", moduleTag, displayTitle]];
            }
        }
        
        @synchronized(self) {
            if (!vitalityTaskQueue) {
                vitalityTaskQueue = [NSMutableArray array];
            }
        }
        
        // 1. 签到处理 (仅在开启领奖励与寻宝时处理，优先适配现代协议 forestSignVOList，兼容 forestSignVO 及 legacy energySignVO)
        NSDictionary *signVO = nil;
        if ([data[@"forestSignVOList"] isKindOfClass:NSArray.class]) {
            NSArray *signList = data[@"forestSignVOList"];
            for (id item in signList) {
                if ([item isKindOfClass:NSDictionary.class]) {
                    signVO = item;
                    break;
                }
            }
        }
        if (!signVO && [data[@"forestSignVO"] isKindOfClass:NSDictionary.class]) {
            signVO = data[@"forestSignVO"];
        }
        if (!signVO && [args[@"forestSignVO"] isKindOfClass:NSDictionary.class]) {
            signVO = args[@"forestSignVO"];
        }
        if (!signVO && [data[@"energySignVO"] isKindOfClass:NSDictionary.class]) {
            signVO = data[@"energySignVO"];
        }
        if (!signVO && [args[@"energySignVO"] isKindOfClass:NSDictionary.class]) {
            signVO = args[@"energySignVO"];
        }
        if (!signVO && [data[@"signModel"] isKindOfClass:NSDictionary.class]) {
            signVO = data[@"signModel"];
        }
        if (!signVO && [args[@"signModel"] isKindOfClass:NSDictionary.class]) {
            signVO = args[@"signModel"];
        }
        if (self.enableAutoRewardTasks && signVO) {
            NSString *signId = [signVO[@"signId"] isKindOfClass:NSString.class] ? signVO[@"signId"] : ([signVO[@"entityId"] isKindOfClass:NSString.class] ? signVO[@"entityId"] : @"");
            NSString *currKey = [signVO[@"currentSignKey"] isKindOfClass:NSString.class] ? signVO[@"currentSignKey"] : @"";
            NSString *signSceneCode = [signVO[@"sceneCode"] isKindOfClass:NSString.class] ? signVO[@"sceneCode"] : @"ANTFOREST_ENERGY_TASK_SIGN";
            NSArray *records = [signVO[@"signRecords"] isKindOfClass:NSArray.class] ? signVO[@"signRecords"] : nil;
            BOOL isSignedToday = NO;
            if (signVO[@"signed"] != nil) {
                isSignedToday = [signVO[@"signed"] boolValue];
            }
            for (id r in records) {
                if ([r isKindOfClass:NSDictionary.class]) {
                    NSString *rk = r[@"signKey"];
                    if ([rk isEqualToString:currKey] || [rk isEqualToString:getCurrentDateString()]) {
                        isSignedToday = [r[@"signed"] boolValue];
                        break;
                    }
                }
            }
            NSString *signTaskKey = @"SIGN_TODAY";
            if (isSignedToday) {
                @synchronized(self) {
                    if (![gDailyCompletedTasks containsObject:signTaskKey]) {
                        [gDailyCompletedTasks addObject:signTaskKey];
                        saveDailyTaskCache();
                        [self recordStage:@"领奖励：检测到今日已完成能量签到，直接执行常规任务与阶梯大奖"];
                    }
                }
            } else if (signId.length) {
                // 服务端明确未签到，立即清除可能存在的本地误缓存
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:signTaskKey]) {
                        [gDailyCompletedTasks removeObject:signTaskKey];
                        saveDailyTaskCache();
                    }
                }
                // 优先执行能量签到以激活今日累计阶梯奖励，但绝不阻断后续常规任务解析入队，杜绝死锁与零点任务瘫痪
                BOOL alreadyInQueue = NO;
                @synchronized(self) {
                    for (NSDictionary *q in vitalityTaskQueue) {
                        if ([q[@"action"] isEqualToString:@"sign"]) { alreadyInQueue = YES; break; }
                    }
                }
                if (!alreadyInQueue) {
                    [self recordStage:@"领奖励：检测到今日尚未签到，优先执行能量签到以激活今日累计阶梯奖励..."];
                    @synchronized(self) {
                        [vitalityTaskQueue insertObject:@{
                            @"action": @"sign",
                            @"signId": signId,
                            @"sceneCode": signSceneCode,
                            @"title": @"每日签到",
                            @"awardName": @"能量"
                        } atIndex:0];
                    }
                } else if (signId.length) {
                    @synchronized(self) {
                        for (NSUInteger i = 0; i < vitalityTaskQueue.count; i++) {
                            NSDictionary *q = vitalityTaskQueue[i];
                            if ([q[@"action"] isEqualToString:@"sign"]) {
                                NSMutableDictionary *mq = [q mutableCopy];
                                mq[@"signId"] = signId;
                                if (signSceneCode.length) mq[@"sceneCode"] = signSceneCode;
                                [vitalityTaskQueue replaceObjectAtIndex:i withObject:mq];
                                break;
                            }
                        }
                    }
                }
            }
        }
        
        // 2. 收集任务列表（兼容神奇物种 data.taskGroupInfoList 嵌套结构）
        NSMutableArray<NSDictionary *> *allTaskList = [NSMutableArray array];
        NSDictionary *nestedData = [data[@"data"] isKindOfClass:NSDictionary.class] ? data[@"data"] : nil;
        NSArray *candidateGroupKeys = @[@"forestTasksNew", @"stageTaskList", @"stageInfoList", @"stagePrizeList", @"stageAwards", @"accumulateTasks", @"ladderTasks", @"taskGroupList", @"taskGroupInfoList", @"forestTasks", @"challengeTasks", @"challengeTaskList", @"pkTaskList", @"pkTasks", @"subTaskList", @"taskList"];
        for (NSDictionary *container in (nestedData ? @[data, nestedData] : @[data])) {
            for (NSString *key in candidateGroupKeys) {
                NSArray *arr = [container[key] isKindOfClass:NSArray.class] ? container[key] : nil;
                if (arr.count > 0) {
                    for (id g in arr) {
                        if ([g isKindOfClass:NSDictionary.class]) {
                            NSArray *subList = g[@"taskInfoList"] ?: g[@"taskList"] ?: g[@"subTaskList"] ?: g[@"tasks"];
                            if ([subList isKindOfClass:NSArray.class]) [allTaskList addObjectsFromArray:subList];
                            else if (g[@"taskBaseInfo"] || g[@"taskType"] || g[@"taskId"]) [allTaskList addObject:g];
                        }
                    }
                }
            }
        }
        NSArray *topList = [data[@"taskInfoList"] isKindOfClass:NSArray.class] ? data[@"taskInfoList"] : ([data[@"taskList"] isKindOfClass:NSArray.class] ? data[@"taskList"] : nil);
        if (topList.count > 0) {
            [allTaskList addObjectsFromArray:topList];
        }
        NSDictionary *playInfo = [data[@"taskTriggerPlayInfo"] isKindOfClass:NSDictionary.class] ? data[@"taskTriggerPlayInfo"] : ([args[@"taskTriggerPlayInfo"] isKindOfClass:NSDictionary.class] ? args[@"taskTriggerPlayInfo"] : nil);
        NSArray *leyuanTasks = [playInfo[@"taskList"] isKindOfClass:NSArray.class] ? playInfo[@"taskList"] : nil;
        if (leyuanTasks.count > 0) {
            [allTaskList addObjectsFromArray:leyuanTasks];
        }
        // 展开父子复合任务（如 TEST_LEAF_TASK 逛农场得落叶肥料 -> TEST_LEAF_CONVERT_TASK），自动完成带 autoCompleteTask=true 的子任务
        NSMutableArray<NSDictionary *> *expandedChildren = [NSMutableArray array];
        for (id parentItem in allTaskList) {
            if (![parentItem isKindOfClass:NSDictionary.class]) continue;
            NSArray *children = [parentItem[@"childTaskTypeList"] isKindOfClass:NSArray.class] ? parentItem[@"childTaskTypeList"] : nil;
            if (!children.count) continue;
            for (id child in children) {
                if (![child isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *cBase = [child[@"taskBaseInfo"] isKindOfClass:NSDictionary.class] ? child[@"taskBaseInfo"] : child;
                NSString *cStatus = [cBase[@"taskStatus"] isKindOfClass:NSString.class] ? cBase[@"taskStatus"] : @"";
                if (![cStatus isEqualToString:@"TODO"]) continue;
                NSDictionary *cBiz = nil;
                id rawCBiz = cBase[@"bizInfo"] ?: child[@"bizInfo"];
                if ([rawCBiz isKindOfClass:NSDictionary.class]) {
                    cBiz = rawCBiz;
                } else if ([rawCBiz isKindOfClass:NSString.class]) {
                    NSData *cbd = [(NSString *)rawCBiz dataUsingEncoding:NSUTF8StringEncoding];
                    if (cbd) cBiz = [NSJSONSerialization JSONObjectWithData:cbd options:0 error:nil];
                }
                if ([cBiz isKindOfClass:NSDictionary.class] && [cBiz[@"autoCompleteTask"] boolValue]) {
                    [expandedChildren addObject:child];
                }
            }
        }
        if (expandedChildren.count > 0) {
            [allTaskList addObjectsFromArray:expandedChildren];
        }
        
        if (!respSceneCode.length || [respSceneCode isEqualToString:@"(null)"]) {
            for (id t in allTaskList) {
                if ([t isKindOfClass:NSDictionary.class]) {
                    NSDictionary *bi = [t[@"taskBaseInfo"] isKindOfClass:NSDictionary.class] ? t[@"taskBaseInfo"] : t;
                    NSString *sc = bi[@"sceneCode"] ?: t[@"sceneCode"] ?: t[@"iepSceneCode"];
                    if (sc.length) {
                        respSceneCode = sc;
                        break;
                    }
                }
            }
        }
        
        NSMutableArray<NSDictionary *> *newlyParsedTasks = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *accTasks = [NSMutableArray array];
        NSInteger leyuanDoneCount = 0;
        NSInteger leyuanSkippedCount = 0;
        
        for (id t in allTaskList) {
            if (![t isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *baseInfo = [t[@"taskBaseInfo"] isKindOfClass:NSDictionary.class] ? t[@"taskBaseInfo"] : t;
            NSString *taskType = [baseInfo[@"taskType"] isKindOfClass:NSString.class] ? baseInfo[@"taskType"] : ([t[@"taskId"] isKindOfClass:NSString.class] ? t[@"taskId"] : ([t[@"deliveryId"] isKindOfClass:NSString.class] ? t[@"deliveryId"] : @""));
            if (!taskType.length) continue;
            NSString *sceneCode = [baseInfo[@"sceneCode"] isKindOfClass:NSString.class] ? baseInfo[@"sceneCode"] : ([t[@"sceneCode"] isKindOfClass:NSString.class] ? t[@"sceneCode"] : ([t[@"iepSceneCode"] isKindOfClass:NSString.class] ? t[@"iepSceneCode"] : @"ANTFOREST_VITALITY_TASK"));
            NSString *taskStatus = [baseInfo[@"taskStatus"] isKindOfClass:NSString.class] ? baseInfo[@"taskStatus"] : ([t[@"taskStatus"] isKindOfClass:NSString.class] ? t[@"taskStatus"] : ([t[@"status"] isKindOfClass:NSString.class] ? t[@"status"] : @"")); // TODO, FINISHED, RECEIVED
            NSString *bizInfoStr = baseInfo[@"bizInfo"] ?: t[@"bizInfo"];
            
            NSDictionary *bizInfo = nil;
            if ([bizInfoStr isKindOfClass:NSString.class]) {
                NSData *bd = [bizInfoStr dataUsingEncoding:NSUTF8StringEncoding];
                if (bd) bizInfo = [NSJSONSerialization JSONObjectWithData:bd options:0 error:nil];
            } else if ([bizInfoStr isKindOfClass:NSDictionary.class]) {
                bizInfo = (NSDictionary *)bizInfoStr;
            }
            
            id rawTitle = bizInfo[@"taskTitle"] ?: bizInfo[@"title"] ?: t[@"title"] ?: t[@"taskTitle"] ?: baseInfo[@"taskTitle"] ?: taskType;
            NSString *taskTitle = [rawTitle isKindOfClass:NSString.class] ? (NSString *)rawTitle : ([rawTitle respondsToSelector:@selector(stringValue)] ? [rawTitle stringValue] : taskType);
            if (![taskTitle isKindOfClass:NSString.class]) taskTitle = taskType;
            BOOL autoCompleteTask = [bizInfo[@"autoCompleteTask"] boolValue];
            NSString *awardName = bizInfo[@"energy"] ?: bizInfo[@"vitality"] ?: ([taskTitle containsString:@"机会"] ? @"抽奖机会" : @"奖励");
            if (![awardName isKindOfClass:NSString.class]) awardName = @"奖励";
            
            NSDictionary *rights = [t[@"taskRights"] isKindOfClass:NSDictionary.class] ? t[@"taskRights"] : nil;
            NSInteger alreadyReceive = [rights[@"alreadyReceiveAwardCount"] integerValue];
            NSInteger rightsTimes = [rights[@"rightsTimes"] integerValue];
            NSInteger rightsTimesLimit = [rights[@"rightsTimesLimit"] integerValue];
            if (rightsTimesLimit <= 0) rightsTimesLimit = [baseInfo[@"rightsTimesLimit"] integerValue];
            if (rightsTimesLimit <= 0) rightsTimesLimit = [t[@"rightsTimesLimit"] integerValue];
            if (alreadyReceive <= 0) alreadyReceive = [baseInfo[@"alreadyReceiveAwardCount"] integerValue];
            if (alreadyReceive <= 0) alreadyReceive = [t[@"alreadyReceiveAwardCount"] integerValue];
            if (rightsTimes <= 0) rightsTimes = [baseInfo[@"rightsTimes"] integerValue];
            if (rightsTimes <= 0) rightsTimes = [t[@"rightsTimes"] integerValue];
            
            id extVal = t[@"extend"] ?: baseInfo[@"extend"];
            if ([extVal isKindOfClass:NSString.class] && [extVal containsString:@"alreadyReceiveAwardCount"]) {
                NSDictionary *ed = [NSJSONSerialization JSONObjectWithData:[extVal dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                if (ed[@"alreadyReceiveAwardCount"]) alreadyReceive = [ed[@"alreadyReceiveAwardCount"] integerValue];
            } else if ([extVal isKindOfClass:NSDictionary.class] && extVal[@"alreadyReceiveAwardCount"]) {
                alreadyReceive = [extVal[@"alreadyReceiveAwardCount"] integerValue];
            }
            if ([bizInfo isKindOfClass:NSDictionary.class]) {
                if (rightsTimesLimit <= 0 && bizInfo[@"canDoTaskTimesLimit"]) {
                    rightsTimesLimit = [bizInfo[@"canDoTaskTimesLimit"] integerValue];
                }
                if (bizInfo[@"doneTimes"]) {
                    NSInteger dt = [bizInfo[@"doneTimes"] integerValue];
                    if (dt > rightsTimes) rightsTimes = dt;
                }
                if (bizInfo[@"taskDoneTimes"]) {
                    NSInteger tdt = [bizInfo[@"taskDoneTimes"] integerValue];
                    if (tdt > rightsTimes) rightsTimes = tdt;
                }
            }
            
            NSString *taskKey = [NSString stringWithFormat:@"%@:%@", sceneCode, taskType];
            NSInteger taskRequire = [baseInfo[@"taskRequire"] integerValue];
            NSInteger taskProgress = [baseInfo[@"taskProgress"] integerValue];
            NSInteger awardCount = [rights[@"awardCount"] integerValue];
            if (awardCount <= 0) awardCount = [t[@"awardCount"] integerValue];
            if (awardCount <= 0) awardCount = [baseInfo[@"awardCount"] integerValue];
            
            // 优先评估多阶段任务未完成状态
            BOOL isMultiIncomplete = isMultiStageIncompleteTask(taskTitle, taskProgress, taskRequire) || isMultiStageTaskFromDict(t, baseInfo, bizInfo);
            
            // 待领取状态判定：
            // 1. 服务端 taskStatus 明确为 FINISHED, CAN_RECEIVE, WAIT_AWARD, WAIT_RECEIVE 等；
            // 2. 进度已达标且未领完：taskRequire > 0 && taskProgress >= taskRequire && (rightsTimesLimit <= 0 || alreadyReceive < rightsTimesLimit)；
            // 3. 严禁将 TODO 或 INIT 状态的任务判定为待领取（TODO任务尚未完成，绝不能直接领奖，必须作为 browse 或 finish 执行）；
            // 4. 严禁使用 finishedBtnText！finishedBtnText 仅为任务完结后展示的静态文案模板，未完成时服务端也会下发。
            //    只有当前 active 按钮 btnText 明确表示可领取且 taskStatus 非 TODO 时，才作为待领依据。
            BOOL isTodoStatus = [taskStatus isEqualToString:@"TODO"] ||
                                [taskStatus isEqualToString:@"INIT"] ||
                                [taskStatus isEqualToString:@"WAIT_TODO"] ||
                                [taskStatus isEqualToString:@"NOT_START"] ||
                                [taskStatus isEqualToString:@"DOING"] ||
                                [taskStatus isEqualToString:@"IN_PROGRESS"];
            
            NSString *btnText = bizInfo[@"btnText"] ?: bizInfo[@"buttonText"] ?: baseInfo[@"btnText"] ?: t[@"btnText"] ?: @"";
            if (!btnText.length && [t[@"taskDisplayConfig"] isKindOfClass:NSDictionary.class]) {
                btnText = t[@"taskDisplayConfig"][@"buttonText"] ?: t[@"taskDisplayConfig"][@"btnText"] ?: @"";
            }
            BOOL isClaimBtn = ([btnText containsString:@"去领取"]) ||
                              ([btnText containsString:@"领"] && ![btnText containsString:@"去"]) ||
                              [btnText isEqualToString:@"领取"] || [btnText isEqualToString:@"领奖"] ||
                              [btnText isEqualToString:@"领步数"] || [btnText isEqualToString:@"立即领取"] ||
                              [btnText isEqualToString:@"领取奖励"] || [btnText isEqualToString:@"领饲料"] ||
                              [btnText isEqualToString:@"领机会"] || [btnText isEqualToString:@"领摸鱼次数"] ||
                              [btnText isEqualToString:@"领能量"] || [btnText isEqualToString:@"领取能量"] ||
                              [btnText isEqualToString:@"收下"] || [btnText isEqualToString:@"开心收下"];
            BOOL isStatusCanReceive = [taskStatus isEqualToString:@"FINISHED"] ||
                                      [taskStatus isEqualToString:@"CAN_RECEIVE"] ||
                                      [taskStatus isEqualToString:@"WAIT_AWARD"] ||
                                      [taskStatus isEqualToString:@"WAIT_RECEIVE"] ||
                                      [taskStatus isEqualToString:@"TO_RECEIVE"] ||
                                      [taskStatus isEqualToString:@"SUCCESS"];
            BOOL isProgressMet = (!isTodoStatus && taskRequire > 0 && taskProgress >= taskRequire && (rightsTimesLimit <= 0 || alreadyReceive < rightsTimesLimit));
            BOOL isDoneTimesMet = (!isTodoStatus && [bizInfo isKindOfClass:NSDictionary.class] && [bizInfo[@"doneTimes"] integerValue] > alreadyReceive && [bizInfo[@"doneTimes"] integerValue] > 0);
            
            BOOL hasPendingAward = NO;
            if (isClaimBtn || isStatusCanReceive || isProgressMet || isDoneTimesMet) {
                hasPendingAward = YES;
            }
            
            // 严禁将能量克数型 alreadyReceiveAwardCount（如 10g）与次数上限 rightsTimesLimit（如 6 次）错误比较！
            // 仅用 rightsTimes >= rightsTimesLimit，或 awardCount > 0 且 alreadyReceive >= awardCount 判断是否全部领完
            BOOL isCountLimitReached = (rightsTimesLimit > 0 && rightsTimes >= rightsTimesLimit);
            BOOL isAwardAmountReached = (awardCount > 0 && alreadyReceive >= awardCount && rightsTimesLimit <= 0);
            BOOL isAllFinished = !hasPendingAward && !isMultiIncomplete && (
                ([taskStatus isEqualToString:@"RECEIVED"] && (rightsTimesLimit <= 0 || rightsTimes >= rightsTimesLimit)) ||
                isCountLimitReached ||
                isAwardAmountReached
            );
            if (isAllFinished) {
                @synchronized(self) {
                    [gDailyCompletedTasks addObject:taskKey];
                    saveDailyTaskCache();
                }
                if (leyuanTasks && [leyuanTasks containsObject:t]) {
                    leyuanDoneCount++;
                }
                continue;
            }
            
            // 如果存在待领奖且之前在失败列表中，仅在重试未超限时给予机会，绝不无限制抹除重试计数
            BOOL isTaobaoTask = [taskTitle containsString:@"淘宝"] || [taskType.lowercaseString containsString:@"taobao"] || [taskType.lowercaseString containsString:@"tb_"];
            if (isTaobaoTask && !isAllFinished) {
                // 淘宝任务只要服务端非已完结状态，立即清除历史已完成误缓存，确保稳定执行（失败缓存交由轮次熔断控制，严禁实时清除导致死循环）
                @synchronized(self) {
                    [gDailyCompletedTasks removeObject:taskKey];
                    saveDailyTaskCache();
                }
            } else if (hasPendingAward) {
                @synchronized(self) {
                    [gDailyCompletedTasks removeObject:taskKey];
                    if ([gDailyFailedTasks containsObject:taskKey]) {
                        NSInteger currRetries = [gVitalityTaskRetryCounts[taskKey] integerValue];
                        if (currRetries < 3) {
                            [gDailyFailedTasks removeObject:taskKey];
                        }
                    }
                    saveDailyTaskCache();
                }
            } else if (isTodoStatus) {
                // 服务端明确为待完成状态，必须清除旧版残留的已完成误缓存，但严禁清除失败缓存避免死循环重试
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:taskKey]) {
                        [gDailyCompletedTasks removeObject:taskKey];
                        saveDailyTaskCache();
                    }
                }
            } else if (isMultiIncomplete) {
                // 服务端仍为 TODO 时必须撤销旧版留下的误缓存：只要任务未彻底完结，必须立即从已完成缓存中主动撤销移除
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:taskKey]) {
                        [gDailyCompletedTasks removeObject:taskKey];
                        saveDailyTaskCache();
                    }
                }
            }
            
            // 如果今日已完成且服务端状态非待完成，坚决跳过，绝不重复排队
            if ([gDailyCompletedTasks containsObject:taskKey] && !isMultiIncomplete && !isTodoStatus && !isTaobaoTask) {
                if (leyuanTasks && [leyuanTasks containsObject:t]) {
                    leyuanDoneCount++;
                }
                continue;
            }
            
            // 针对失败任务，坚决跳过，杜绝重复排队重试导致死循环
            if ([gDailyFailedTasks containsObject:taskKey]) {
                if (leyuanTasks && [leyuanTasks containsObject:t]) {
                    leyuanSkippedCount++;
                }
                continue;
            }

            // 阶梯大奖 (阶段宝箱 / 额外累计奖励) 优先提取处理，坚决排除出普通任务过滤体系并设置独立防死循环
            NSDictionary *groupInfo = [t[@"taskGroupInfo"] isKindOfClass:NSDictionary.class] ? t[@"taskGroupInfo"] : nil;
            NSString *groupType = groupInfo[@"taskGroupType"] ?: @"";
            NSString *taskMode = baseInfo[@"taskMode"] ?: t[@"taskMode"] ?: @"";
            BOOL isAccTask = ([groupType containsString:@"ACC"] || [groupType containsString:@"STAGE"] || [groupType containsString:@"LADDER"] ||
                              [taskMode containsString:@"ACC"] ||
                              [taskType hasPrefix:@"acc_"] || [taskType containsString:@"_acc_"] || [taskType containsString:@"ACC_"] || [taskType containsString:@"_ACC_"] ||
                              [taskType containsString:@"stage_"] || [taskType containsString:@"STAGE_"]);
            
            if (isAccTask) {
                NSString *accTaskKey = [NSString stringWithFormat:@"%@:%@", sceneCode, taskType];
                NSInteger accRetries = [gVitalityTaskRetryCounts[accTaskKey] integerValue];
                if (accRetries >= 3 || [gDailyFailedTasks containsObject:accTaskKey]) {
                    @synchronized(self) {
                        if (![gDailyFailedTasks containsObject:accTaskKey]) {
                            [gDailyFailedTasks addObject:accTaskKey];
                            saveDailyTaskCache();
                        }
                    }
                    continue;
                }
                
                NSInteger awardCount = [rights[@"awardCount"] integerValue];
                if (awardCount <= 0) {
                    awardCount = [bizInfo[@"awardCount"] integerValue];
                }
                if (awardCount <= 0) {
                    awardCount = [bizInfo[@"energy"] integerValue];
                }
                
                BOOL isAccTodo = [taskStatus isEqualToString:@"TODO"] || [taskStatus isEqualToString:@"INIT"];
                BOOL isProgressMet = (taskRequire > 0 && taskProgress >= taskRequire);
                // 严禁将未达成门槛的锁死阶段误判为可领（杜绝 (alreadyReceive == 0 && rightsTimes > 0) 导致的虚假死循环领奖）
                BOOL canClaim = (![taskStatus isEqualToString:@"RECEIVED"] &&
                                 ([taskStatus isEqualToString:@"FINISHED"] ||
                                  [taskStatus isEqualToString:@"CAN_RECEIVE"] ||
                                  [taskStatus isEqualToString:@"WAIT_AWARD"] ||
                                  [taskStatus isEqualToString:@"WAIT_RECEIVE"] ||
                                  (!isAccTodo && isProgressMet) ||
                                  (!isAccTodo && rightsTimesLimit > 0 && alreadyReceive < rightsTimesLimit && rightsTimes > alreadyReceive)));
                
                if (canClaim) {
                    BOOL alreadyInAccQueue = NO;
                    @synchronized(self) {
                        for (NSDictionary *q in vitalityTaskQueue) {
                            if ([q[@"taskType"] isEqualToString:taskType] && [q[@"sceneCode"] isEqualToString:sceneCode]) {
                                alreadyInAccQueue = YES;
                                break;
                            }
                        }
                    }
                    if (!alreadyInAccQueue) {
                        for (NSDictionary *q in accTasks) {
                            if ([q[@"taskType"] isEqualToString:taskType] && [q[@"sceneCode"] isEqualToString:sceneCode]) {
                                alreadyInAccQueue = YES;
                                break;
                            }
                        }
                    }
                    if (!alreadyInAccQueue) {
                        BOOL isRawIdTitle = [taskTitle isEqualToString:taskType] || [taskTitle containsString:@"#"] || [taskTitle hasPrefix:@"acc_"] || [taskTitle hasPrefix:@"ANTFOREST_"];
                        NSString *cleanAccTitle = (!isRawIdTitle && taskTitle.length) ? taskTitle : @"今日累计阶梯奖励";
                        [accTasks addObject:@{
                            @"action": @"receive",
                            @"taskType": taskType,
                            @"sceneCode": sceneCode,
                            @"title": cleanAccTitle,
                            @"awardName": (awardCount > 0) ? [NSString stringWithFormat:@"%ldg 能量", (long)awardCount] : @"阶梯能量",
                            @"isAcc": @YES
                        }];
                    }
                }
                continue;
            }

            // 跨轮次硬性每日执行上限熔断（封顶 effectiveLimit <= 10，杜绝服务端下发高配额任务无限刷屏）
            NSInteger dailyExecs = [gDailyTaskExecCounts[taskKey] integerValue];
            NSInteger effectiveLimit = (rightsTimesLimit > 0) ? MIN(rightsTimesLimit, 10) : 1;
            NSInteger maxDailyExecs = (effectiveLimit > 1) ? (effectiveLimit + 2) : 3;
            if (dailyExecs >= maxDailyExecs) {
                @synchronized(self) {
                    if (![gDailyFailedTasks containsObject:taskKey]) {
                        [gDailyFailedTasks addObject:taskKey];
                        saveDailyTaskCache();
                    }
                }
                continue;
            }

            // 进度感知防死循环熔断：仅当多轮任务真实推进了 rightsTimes（如 0/6 -> 1/6 -> 2/6）才清零重试计数；
            // 若连续尝试无进度，无论 rightsTimesLimit 多大均在 maxRetries=3 内立即熔断
            @synchronized(self) {
                if (!gLastTaskRightsTimes) gLastTaskRightsTimes = [NSMutableDictionary dictionary];
                NSNumber *prevRightsNum = gLastTaskRightsTimes[taskKey];
                if (prevRightsNum != nil && rightsTimes > [prevRightsNum integerValue]) {
                    gVitalityTaskRetryCounts[taskKey] = @0;
                }
                if (prevRightsNum == nil || rightsTimes > [prevRightsNum integerValue]) {
                    gLastTaskRightsTimes[taskKey] = @(rightsTimes);
                }
            }
            NSInteger vRetries = [gVitalityTaskRetryCounts[taskKey] integerValue];
            NSInteger maxRetries = (rightsTimesLimit > 1 || hasPendingAward) ? 3 : 2;
            if (vRetries >= maxRetries || [gDailyFailedTasks containsObject:taskKey]) {
                @synchronized(self) {
                    if (![gDailyFailedTasks containsObject:taskKey]) {
                        [gDailyFailedTasks addObject:taskKey];
                        saveDailyTaskCache();
                    }
                }
                NSString *moduleTag = @"森林寻宝/任务中心";
                if ([sceneCode containsString:@"OCEAN"] || [sceneCode containsString:@"RESCUE"]) {
                    moduleTag = @"神奇海洋";
                } else if ([sceneCode containsString:@"FARM"] || [sceneCode containsString:@"ORCHARD"] || [sceneCode isEqualToString:@"10021"] || [sceneCode isEqualToString:@"3646"] || [sceneCode hasPrefix:@"BABA_"]) {
                    moduleTag = @"芭芭农场";
                } else if ([sceneCode containsString:@"AIFISH"]) {
                    moduleTag = @"AI摸鱼";
                } else if ([sceneCode containsString:@"ANTDODO"] || [sceneCode containsString:@"DODO"]) {
                    moduleTag = @"神奇物种";
                } else if ([sceneCode containsString:@"MONOPOLY"] || [sceneCode containsString:@"HSDWY"]) {
                    moduleTag = @"新版保护地";
                } else if ([sceneCode containsString:@"LEYUAN"] || [sceneCode containsString:@"GAME"] || [sceneCode containsString:@"COMMON"]) {
                    moduleTag = @"绿洲乐园";
                }
                [self recordStage:[NSString stringWithFormat:@"%@：任务 [%@] 连续多次尝试未成功，判定需端内手动交互，跳过本轮", moduleTag, taskTitle]];
                continue;
            }
            
            NSString *taskNode = baseInfo[@"taskNode"] ?: @"";
            if ([taskNode isEqualToString:@"PARENT"] && !hasPendingAward && ![taskStatus isEqualToString:@"FINISHED"]) {
                continue;
            }
            
            // 仅拦截未完成的高风险任务与不可通过RPC自动完成的任务（已完成待领奖的任务绝不拦截，允许自动领奖）
            // 芭芭农场任务统一交由 handleFarmResponse: 专属解析，杜绝与 handleVitalityTaskListResponse: 双重入队和原始 ID 噪声
            if ([sceneCode containsString:@"FARM"] || [sceneCode containsString:@"ORCHARD"] || [sceneCode isEqualToString:@"10021"] || [sceneCode isEqualToString:@"3646"] || [sceneCode hasPrefix:@"BABA_"]) {
                continue;
            } else if ([sceneCode containsString:@"AIFISH"]) {
                if (!self.enableAutoAIFish) continue;
                if (!hasPendingAward && ![taskStatus isEqualToString:@"FINISHED"] && ![taskStatus isEqualToString:@"CAN_RECEIVE"] && !isSafeAIFishTask(taskType, taskTitle)) continue;
            } else if ([sceneCode containsString:@"RESCUE"] || [sceneCode containsString:@"OCEAN"]) {
                if (!self.enableAutoOceanTasks) continue;
                if (!hasPendingAward && ![taskStatus isEqualToString:@"FINISHED"] && ![taskStatus isEqualToString:@"CAN_RECEIVE"] && !isSafeOceanTask(taskType, taskTitle)) continue;
            } else if ([sceneCode containsString:@"ANTDODO"] || [sceneCode containsString:@"DODO"]) {
                if (!self.enableAutoDodoTasks) continue;
                if (!hasPendingAward && ![taskStatus isEqualToString:@"FINISHED"] && ![taskStatus isEqualToString:@"CAN_RECEIVE"] && !isSafeDodoTask(taskType, taskTitle, baseInfo)) continue;
            } else if ([sceneCode containsString:@"MONOPOLY"] || [sceneCode containsString:@"HSDWY"]) {
                if (!self.enableAutoPatrolNew) continue;
                if (!hasPendingAward && ![taskStatus isEqualToString:@"FINISHED"] && ![taskStatus isEqualToString:@"CAN_RECEIVE"] && !isSafeMonopolyTask(taskType, taskTitle)) continue;
            } else {
                if (!self.enableAutoRewardTasks) continue;
                BOOL isLeyuanOptionalItem = (leyuanTasks && [leyuanTasks containsObject:t]);
                if (!hasPendingAward && ![taskStatus isEqualToString:@"CAN_RECEIVE"]) {
                    BOOL isLeyuanRealRisk = ([taskTitle containsString:@"充值"] || [taskTitle containsString:@"支付"] || [taskTitle containsString:@"下单"] || [taskTitle containsString:@"付款"] || [taskTitle containsString:@"购买"] || [taskTitle containsString:@"月卡"] || [taskTitle containsString:@"缴费"] || (([taskTitle containsString:@"完成"] || [taskTitle containsString:@"做"]) && [taskTitle containsString:@"订单"]) || ([taskTitle containsString:@"开"] && [taskTitle containsString:@"宝箱"]) || [taskType.lowercaseString containsString:@"top_up"] || [taskType.lowercaseString containsString:@"charge"]);
                    if (isLeyuanOptionalItem && !isLeyuanRealRisk) {
                        // 对齐 Sesame-GR queryOptionalPlay：绿洲乐园限时福利非充值/非交易类任务统一放行（走游戏中心无UI进入+finishTask+receiveTaskAwardopengreen）
                    } else {
                        if (isLeyuanOptionalItem && ![taskStatus isEqualToString:@"FINISHED"] && !isSafeRewardTask(taskType, taskTitle)) {
                            leyuanSkippedCount++;
                        }
                        if (![taskStatus isEqualToString:@"FINISHED"] && !isSafeRewardTask(taskType, taskTitle)) continue;
                    }
                }
            }
            
            NSString *prodPlayType = baseInfo[@"taskProdPlayType"] ?: @"";
            NSString *prodParamStr = baseInfo[@"prodPlayParam"];
            NSString *caQuotaId = nil;
            if ([prodParamStr isKindOfClass:NSString.class]) {
                NSData *pd = [prodParamStr dataUsingEncoding:NSUTF8StringEncoding];
                if (pd) {
                    NSDictionary *pObj = [NSJSONSerialization JSONObjectWithData:pd options:0 error:nil];
                    if (pObj[@"caQuotaId"]) caQuotaId = pObj[@"caQuotaId"];
                }
            }
            
            // 检查队列中是否已经排队
            BOOL alreadyQueued = NO;
            @synchronized(self) {
                for (NSDictionary *q in vitalityTaskQueue) {
                    if ([q[@"taskType"] isEqualToString:taskType] && [q[@"sceneCode"] isEqualToString:sceneCode]) {
                        alreadyQueued = YES;
                        break;
                    }
                }
            }
            if (alreadyQueued) continue;
            
            NSString *jumpUrl = baseInfo[@"taskJumpUrl"] ?: bizInfo[@"taskJumpUrl"] ?: bizInfo[@"jumpUrl"] ?: bizInfo[@"targetUrl"] ?: t[@"taskJumpUrl"] ?: t[@"jumpUrl"] ?: t[@"targetUrl"] ?: bizInfo[@"url"] ?: bizInfo[@"actionUrl"] ?: bizInfo[@"h5Url"] ?: bizInfo[@"taskSchema"] ?: bizInfo[@"schema"] ?: bizInfo[@"jumpScheme"] ?: @"";
            if (![jumpUrl isKindOfClass:NSString.class]) jumpUrl = @"";
            
            NSInteger explicitBrowseSec = extractTaskBrowseSeconds(t ?: baseInfo, bizInfo, taskTitle);
            if (isTaobaoTask && explicitBrowseSec < 6) {
                explicitBrowseSec = 6;
            }
            BOOL requiresTimedBrowse = (explicitBrowseSec > 0);
            
            if ([prodPlayType isEqualToString:@"EXCHANGE_ASSET"] || [taskType containsString:@"VITALITY_EXCHANGE"] || [taskType isEqualToString:@"NORMAL_DRAW_EXCHANGE_VITALITY"]) {
                [newlyParsedTasks addObject:@{
                    @"action": @"exchange",
                    @"taskType": taskType,
                    @"sceneCode": sceneCode,
                    @"title": taskTitle,
                    @"caQuotaId": caQuotaId ?: @""
                }];
            } else if (hasPendingAward) {
                [newlyParsedTasks addObject:@{
                    @"action": @"receive",
                    @"taskType": taskType,
                    @"sceneCode": sceneCode,
                    @"title": taskTitle,
                    @"awardName": awardName,
                    @"isMultiStage": @(isMultiIncomplete)
                }];
            } else if (isTodoStatus || (rightsTimesLimit > 0 && rightsTimes < rightsTimesLimit) || isMultiIncomplete) {
                @synchronized(self) {
                    gDailyTaskExecCounts[taskKey] = @([gDailyTaskExecCounts[taskKey] integerValue] + 1);
                }
                if (requiresTimedBrowse) {
                    // 仅对明确要求倒计时/停留指定时长的任务进行定时停留
                    [newlyParsedTasks addObject:@{
                        @"action": @"browse",
                        @"taskType": taskType,
                        @"sceneCode": sceneCode,
                        @"title": taskTitle,
                        @"awardName": awardName,
                        @"jumpUrl": jumpUrl,
                        @"browseSeconds": @(explicitBrowseSec),
                        @"isMultiStage": @(isMultiIncomplete)
                    }];
                } else {
                    // 常规逛一逛/浏览/去完成等即时任务，直接提交完成并领奖，无需停留15秒
                    [newlyParsedTasks addObject:@{
                        @"action": @"finish",
                        @"taskType": taskType,
                        @"sceneCode": sceneCode,
                        @"title": taskTitle,
                        @"jumpUrl": jumpUrl,
                        @"isMultiStage": @(isMultiIncomplete)
                    }];
                    [newlyParsedTasks addObject:@{
                        @"action": @"receive",
                        @"taskType": taskType,
                        @"sceneCode": sceneCode,
                        @"title": taskTitle,
                        @"awardName": awardName,
                        @"isMultiStage": @(isMultiIncomplete)
                    }];
                }
            }
        }
        
        BOOL shouldStartLoop = NO;
        NSUInteger totalQueuedCount = 0;
        @synchronized(self) {
            BOOL isWithinActive = isWithinTaskActiveHours();
            if (newlyParsedTasks.count > 0 && isWithinActive) {
                BOOL isMainVitality = [newlyParsedTasks.firstObject[@"sceneCode"] isEqualToString:@"ANTFOREST_VITALITY_TASK"];
                if (isMainVitality && vitalityTaskQueue.count > 0) {
                    // 主线领奖励任务优先插入队列前方执行（若队首为每日签到，保持签到在第 0 位优先执行）
                    NSInteger insertIdx = 0;
                    if ([vitalityTaskQueue.firstObject[@"action"] isEqualToString:@"sign"]) {
                        insertIdx = 1;
                    }
                    NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(insertIdx, newlyParsedTasks.count)];
                    [vitalityTaskQueue insertObjects:newlyParsedTasks atIndexes:indexes];
                } else {
                    [vitalityTaskQueue addObjectsFromArray:newlyParsedTasks];
                }
            }
            if (accTasks.count > 0 && isWithinActive) {
                [vitalityTaskQueue addObjectsFromArray:accTasks];
            }
            
            // 核心防抢跑保障：若开启领奖励且今日尚未完成签到，必须确保签到任务位于第 0 位优先执行（零点后即可自动签到）
            if (self.enableAutoRewardTasks && ![gDailyCompletedTasks containsObject:@"SIGN_TODAY"]) {
                BOOL hasSignAction = NO;
                for (NSDictionary *q in vitalityTaskQueue) {
                    NSString *act = q[@"action"];
                    if ([act isEqualToString:@"sign"]) { hasSignAction = YES; break; }
                }
                if (!hasSignAction) {
                    NSString *validSignId = [signVO[@"signId"] isKindOfClass:NSString.class] ? signVO[@"signId"] : @"";
                    [self recordStage:@"领奖励：检测到今日尚未签到，优先执行能量签到以激活今日累计阶梯奖励..."];
                    [vitalityTaskQueue insertObject:@{
                        @"action": @"sign",
                        @"signId": validSignId ?: @"",
                        @"sceneCode": @"ANTFOREST_ENERGY_TASK_SIGN",
                        @"title": @"每日签到",
                        @"awardName": @"能量"
                    } atIndex:0];
                }
            }
            
            totalQueuedCount = vitalityTaskQueue.count;
            if (totalQueuedCount > 0 && !vitalityTaskRunning) {
                if (sVitalityAutoRefreshRounds >= kMaxVitalityAutoRefreshRounds) {
                    vitalityTaskRunning = NO;
                    [vitalityTaskQueue removeAllObjects];
                    return;
                }
                shouldStartLoop = YES;
                vitalityTaskRunning = YES;
            }
        }
        
        if (shouldStartLoop) {
            NSString *targetScene = newlyParsedTasks.firstObject[@"sceneCode"] ?: (accTasks.firstObject[@"sceneCode"] ?: respSceneCode);
            NSString *planningPrefix = @"领奖励与森林寻宝";
            if ([targetScene containsString:@"RESCUE"] || [targetScene containsString:@"OCEAN"]) {
                planningPrefix = @"神奇海洋";
            } else if ([targetScene containsString:@"AIFISH"]) {
                planningPrefix = @"AI摸鱼";
            } else if ([targetScene containsString:@"FARM"] || [targetScene containsString:@"ORCHARD"]) {
                planningPrefix = @"芭芭农场";
            } else if ([targetScene containsString:@"MONOPOLY"] || [targetScene containsString:@"HSDWY"]) {
                planningPrefix = @"新版保护地";
            } else if ([targetScene containsString:@"DRAW"] || [targetScene containsString:@"LOTTERY"]) {
                planningPrefix = @"森林寻宝";
            } else if ([targetScene containsString:@"LEYUAN"]) {
                planningPrefix = @"绿洲乐园";
            }
            [self recordStage:[NSString stringWithFormat:@"%@：规划 %lu 项待完成与领奖操作", planningPrefix, (unsigned long)totalQueuedCount]];
            [self executeNextVitalityTask];
        } else if (totalQueuedCount == 0 && !vitalityTaskRunning && allTaskList.count > 0) {
            NSLog(@"[AntForestPort] %@：当前无待领待做任务", respSceneCode);
            if (leyuanTasks.count > 0 && (leyuanDoneCount > 0 || leyuanSkippedCount > 0)) {
                static NSTimeInterval sLastLeyuanSkipLog = 0;
                NSTimeInterval nowSkip = [[NSDate date] timeIntervalSince1970];
                if (nowSkip - sLastLeyuanSkipLog >= 60.0) {
                    sLastLeyuanSkipLog = nowSkip;
                    NSInteger total = leyuanDoneCount + leyuanSkippedCount;
                    if (leyuanSkippedCount > 0) {
                        [self recordStage:[NSString stringWithFormat:@"绿洲乐园：限时福利已完成 %ld/%ld 项（其余 %ld 项需手动交互已跳过）", (long)leyuanDoneCount, (long)total, (long)leyuanSkippedCount]];
                    } else {
                        [self recordStage:[NSString stringWithFormat:@"绿洲乐园：今日 %ld 项限时福利已全部完成", (long)leyuanDoneCount]];
                    }
                }
            }
        }
    } @catch (NSException *e) {
        NSLog(@"[AntForestPort][VitalityTask] Exception in handleVitalityTaskListResponse: %@", e);
    }
}

-(void)handleOceanTaskListResponse:(id)args {
    if (![args isKindOfClass:NSDictionary.class]) return;
    @try {
        initDailyTaskCache();
        NSDictionary *data = args;
        if (data[@"resData"] && [data[@"resData"] isKindOfClass:NSDictionary.class]) {
            data = data[@"resData"];
        }
        NSArray *oceanList = [data[@"antOceanTaskVOList"] isKindOfClass:NSArray.class] ? data[@"antOceanTaskVOList"] : nil;
        if (!oceanList.count) return;
        
        NSLog(@"\n🌊 [神奇海洋·任务探测] ══════════════ 共发现 %lu 个海洋任务 ══════════════", (unsigned long)oceanList.count);
        [self recordStage:[NSString stringWithFormat:@"神奇海洋：探测到 %lu 个任务，正在解析列表...", (unsigned long)oceanList.count]];
        
        NSMutableArray<NSDictionary *> *tasksToQueue = [NSMutableArray array];
        
        for (NSUInteger idx = 0; idx < oceanList.count; idx++) {
            id t = oceanList[idx];
            if (![t isKindOfClass:NSDictionary.class]) continue;
            
            NSString *taskType = [t[@"taskType"] isKindOfClass:NSString.class] ? t[@"taskType"] : @"";
            NSString *sceneCode = [t[@"sceneCode"] isKindOfClass:NSString.class] ? t[@"sceneCode"] : @"ANTOCEAN_TASK";
            NSString *taskStatus = [t[@"taskStatus"] isKindOfClass:NSString.class] ? t[@"taskStatus"] : @"";
            NSString *awardType = [t[@"awardType"] isKindOfClass:NSString.class] ? t[@"awardType"] : @"";
            NSString *awardCount = [NSString stringWithFormat:@"%@", t[@"awardCount"] ?: @"1"];
            
            NSDictionary *bizInfo = nil;
            id rawBiz = t[@"bizInfo"];
            if ([rawBiz isKindOfClass:NSDictionary.class]) {
                bizInfo = rawBiz;
            } else if ([rawBiz isKindOfClass:NSString.class]) {
                NSData *bd = [(NSString *)rawBiz dataUsingEncoding:NSUTF8StringEncoding];
                if (bd) bizInfo = [NSJSONSerialization JSONObjectWithData:bd options:0 error:nil];
            }
            
            NSString *taskTitle = bizInfo[@"taskTitle"] ?: bizInfo[@"title"] ?: taskType;
            NSString *taskDesc = bizInfo[@"taskDesc"] ?: bizInfo[@"desc"] ?: @"";
            NSString *taskJumpBtn = bizInfo[@"taskJumpBtn"] ?: @"";
            
            NSString *awardDesc = [awardType isEqualToString:@"RIGHTS"] ? [NSString stringWithFormat:@"拼图碎片x%@", awardCount] : [NSString stringWithFormat:@"%@x%@", awardType, awardCount];
            
            // 逐条控制台格式化打印，杜绝系统底层单行超长截断
            NSLog(@"🌊 [海洋任务 %lu/%lu] 标题:【%@】| 标识: %@ | 状态: %@ | 按钮:【%@】| 奖励: %@ | 描述: %@",
                  (unsigned long)(idx + 1), (unsigned long)oceanList.count,
                  taskTitle, taskType, taskStatus, taskJumpBtn, awardDesc, taskDesc);
            
            [self recordProbeLog:[NSString stringWithFormat:@"[神奇海洋 %lu/%lu] 标题:%@ | 标识:%@ | 状态:%@ | 按钮:%@ | 奖励:%@",
                                  (unsigned long)(idx + 1), (unsigned long)oceanList.count,
                                  taskTitle, taskType, taskStatus, taskJumpBtn, awardDesc]];
            
            if (!self.enableAutoOceanTasks) continue;
            
            NSString *taskKey = [NSString stringWithFormat:@"%@:%@", sceneCode, taskType];
            BOOL isMultiIncomplete = isMultiStageIncompleteTask(taskTitle, 0, 0) || isMultiStageTaskFromDict(t, nil, bizInfo);
            
            BOOL canClaim = [taskStatus isEqualToString:@"FINISHED"] ||
                            [taskStatus isEqualToString:@"CAN_RECEIVE"] ||
                            ([taskJumpBtn containsString:@"领"] && ![taskStatus isEqualToString:@"RECEIVED"]);
            
            if (canClaim) {
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:taskKey]) {
                        [gDailyCompletedTasks removeObject:taskKey];
                    }
                    if ([gDailyFailedTasks containsObject:taskKey]) {
                        [gDailyFailedTasks removeObject:taskKey];
                    }
                    saveDailyTaskCache();
                }
                [tasksToQueue addObject:@{
                    @"action": @"receive",
                    @"taskType": taskType,
                    @"sceneCode": sceneCode,
                    @"title": taskTitle,
                    @"awardName": [awardType isEqualToString:@"RIGHTS"] ? @"拼图碎片" : @"海洋奖励",
                    @"scenePrefix": @"神奇海洋",
                    @"isMultiStage": @(isMultiIncomplete)
                }];
                continue;
            }
            
            NSDictionary *rights = [t[@"taskRights"] isKindOfClass:NSDictionary.class] ? t[@"taskRights"] : nil;
            NSInteger alreadyReceive = [rights[@"alreadyReceiveAwardCount"] integerValue];
            NSInteger rightsTimesLimit = [rights[@"rightsTimesLimit"] integerValue];
            NSInteger rightsTimes = [rights[@"rightsTimes"] integerValue];
            if (rightsTimesLimit <= 0) rightsTimesLimit = [t[@"rightsTimesLimit"] integerValue];
            if (rightsTimes <= 0) rightsTimes = [t[@"rightsTimes"] integerValue];
            if (alreadyReceive <= 0) {
                id ext = t[@"extend"];
                if ([ext isKindOfClass:NSString.class] && [ext containsString:@"alreadyReceiveAwardCount"]) {
                    NSDictionary *ed = [NSJSONSerialization JSONObjectWithData:[ext dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                    alreadyReceive = [ed[@"alreadyReceiveAwardCount"] integerValue];
                }
            }
            BOOL isDoneAll = !isMultiIncomplete && ([taskStatus isEqualToString:@"RECEIVED"] || (rightsTimesLimit > 0 && rightsTimes >= rightsTimesLimit));
            if (isDoneAll) {
                @synchronized(self) {
                    [gDailyCompletedTasks addObject:taskKey];
                    saveDailyTaskCache();
                }
                continue;
            }
            
            if ([taskStatus isEqualToString:@"TODO"] || isMultiIncomplete) {
                @synchronized(self) {
                    if ([gDailyCompletedTasks containsObject:taskKey]) {
                        [gDailyCompletedTasks removeObject:taskKey];
                        saveDailyTaskCache();
                    }
                }
            }
            if ([gDailyFailedTasks containsObject:taskKey]) {
                continue;
            }
            if ([gDailyCompletedTasks containsObject:taskKey] && !isMultiIncomplete) {
                continue;
            }
            
            if ([taskStatus isEqualToString:@"TODO"]) {
                if ([taskTitle containsString:@"答题"] || [taskType.lowercaseString containsString:@"dati"]) {
                    [self triggerOceanDailyQuizWithForce:YES];
                } else if (isSafeOceanTask(taskType, taskTitle)) {
                    NSInteger browseSec = extractTaskBrowseSeconds(t, bizInfo, taskTitle);
                    if (browseSec > 0) {
                        NSString *jumpUrl = bizInfo[@"targetUrl"] ?: bizInfo[@"jumpUrl"] ?: @"";
                        [tasksToQueue addObject:@{
                            @"action": @"browse",
                            @"taskType": taskType,
                            @"sceneCode": sceneCode,
                            @"title": taskTitle,
                            @"awardName": [awardType isEqualToString:@"RIGHTS"] ? @"拼图碎片" : @"海洋奖励",
                            @"scenePrefix": @"神奇海洋",
                            @"browseSeconds": @(browseSec),
                            @"jumpUrl": jumpUrl,
                            @"isMultiStage": @(isMultiIncomplete)
                        }];
                    } else {
                        [tasksToQueue addObject:@{
                            @"action": @"finish",
                            @"taskType": taskType,
                            @"sceneCode": sceneCode,
                            @"title": taskTitle,
                            @"isMultiStage": @(isMultiIncomplete)
                        }];
                        [tasksToQueue addObject:@{
                            @"action": @"receive",
                            @"taskType": taskType,
                            @"sceneCode": sceneCode,
                            @"title": taskTitle,
                            @"awardName": [awardType isEqualToString:@"RIGHTS"] ? @"拼图碎片" : @"海洋奖励",
                            @"scenePrefix": @"神奇海洋",
                            @"isMultiStage": @(isMultiIncomplete)
                        }];
                    }
                } else {
                    NSLog(@"🌊 [神奇海洋] 任务【%@】属于互动型/答题/连续签到/外部游戏任务，不支持直接RPC完成，已自动跳过", taskTitle);
                }
            }
        }
        NSLog(@"🌊 [神奇海洋·任务探测] ══════════════════════════════════════════════\n");
        
        if (!self.enableAutoOceanTasks) return;
        if (!tasksToQueue.count) {
            [self recordStage:@"神奇海洋：当前所有有效海洋任务与拼图已全部领取完毕"];
            return;
        }
        
        BOOL shouldStartLoop = NO;
        NSUInteger totalQueued = 0;
        @synchronized(self) {
            if (!vitalityTaskQueue) vitalityTaskQueue = [NSMutableArray array];
            for (NSDictionary *task in tasksToQueue) {
                NSString *tk = [NSString stringWithFormat:@"%@:%@:%@", task[@"sceneCode"], task[@"taskType"], task[@"action"]];
                BOOL alreadyInQueue = NO;
                for (NSDictionary *q in vitalityTaskQueue) {
                    NSString *qk = [NSString stringWithFormat:@"%@:%@:%@", q[@"sceneCode"], q[@"taskType"], q[@"action"]];
                    if ([qk isEqualToString:tk]) { alreadyInQueue = YES; break; }
                }
                if (!alreadyInQueue) {
                    [vitalityTaskQueue addObject:task];
                }
            }
            totalQueued = vitalityTaskQueue.count;
            if (!vitalityTaskRunning && totalQueued > 0) {
                vitalityTaskRunning = YES;
                shouldStartLoop = YES;
            }
        }
        if (shouldStartLoop) {
            [self recordStage:[NSString stringWithFormat:@"神奇海洋：规划 %lu 项待完成与领拼图操作", (unsigned long)tasksToQueue.count]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self executeNextVitalityTask];
            });
        }
    } @catch (NSException *e) {
        NSLog(@"[AntForestPort][OceanTask] Exception in handleOceanTaskListResponse: %@", e);
    }
}

- (void)executeFarmScriptOnWebView:(NSString *)js {
    if (!js.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableSet *targets = [NSMutableSet set];
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        
        // 1. 如果有绑定的 farmBridge，且不是森林主页 bridge，提取其 webView
        id fb = self.farmBridge;
        if (fb && fb != self.jsBridge) {
            if ([fb respondsToSelector:@selector(contentView)]) {
                id cv = [fb contentView];
                if (cv && [cv respondsToSelector:evalSel]) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
                }
            }
            if ([fb respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(fb, @selector(webView));
                if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
            }
        }
        
        // 2. 如果 targets 为空，仅扫描当前显示中的农场 WKWebView（严禁扫描任何森林主页或包含 60000002/home.html 的 WebView）
        if (targets.count == 0) {
            NSArray *windows = [UIApplication sharedApplication].windows;
            for (UIWindow *win in windows) {
                if (!win) continue;
                NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
                while (stack.count > 0) {
                    UIView *v = stack.lastObject;
                    [stack removeLastObject];
                    if ([v respondsToSelector:evalSel]) {
                        if (!v.hidden && v.alpha > 0.01) {
                            // 严格核查 URL：如果是森林主页，坚决排除
                            if ([v respondsToSelector:@selector(URL)]) {
                                NSURL *u = ((id (*)(id, SEL))objc_msgSend)(v, @selector(URL));
                                if (u) {
                                    NSString *us = u.absoluteString.lowercaseString;
                                    if ([us containsString:@"60000002"] || [us containsString:@"180020010001247580"] || [us containsString:@"home.html"] || [us containsString:@"66666674"] || [us containsString:@"antfarm"] || [us containsString:@"manor"] || [us containsString:@"2017090512380701"]) {
                                        continue;
                                    }
                                }
                            }
                            [targets addObject:v];
                        }
                    }
                    [stack addObjectsFromArray:v.subviews];
                }
            }
        }
        
        for (id target in targets) {
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, nil);
                } @catch (NSException *e) {}
            }
        }
    });
}

- (void)openFarmTaskPanelOnWebView {
    // 纯静默 RPC 驱动，禁用 DOM 模拟点击，彻底避免误触农场外链与跳转
}

- (void)claimAllVisibleFarmRewardsOnWebView {
    // 纯静默 RPC 驱动，禁用 DOM 模拟点击，彻底避免误触农场外链与跳转
}

- (void)executeMonopolyScriptOnWebView:(NSString *)js {
    if (!js.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableSet *targets = [NSMutableSet set];
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        
        // 1. 如果有绑定的 monopolyBridge，且不是森林主页 bridge，提取其 webView
        id mb = self.monopolyBridge;
        if (mb && mb != self.jsBridge) {
            if ([mb respondsToSelector:@selector(contentView)]) {
                id cv = [mb contentView];
                if (cv && [cv respondsToSelector:evalSel]) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
                }
            }
            if ([mb respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(mb, @selector(webView));
                if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
            }
        }
        
        // 2. 如果 targets 为空，仅扫描当前显示中的保护地大富翁 WKWebView（排除任何森林主页或包含 60000002/home.html 的 WebView）
        if (targets.count == 0) {
            NSArray *windows = [UIApplication sharedApplication].windows;
            for (UIWindow *win in windows) {
                if (!win) continue;
                NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
                while (stack.count > 0) {
                    UIView *v = stack.lastObject;
                    [stack removeLastObject];
                    if ([v respondsToSelector:evalSel]) {
                        if (!v.hidden && v.alpha > 0.01) {
                            if ([v respondsToSelector:@selector(URL)]) {
                                NSURL *u = ((id (*)(id, SEL))objc_msgSend)(v, @selector(URL));
                                if (u) {
                                    NSString *us = u.absoluteString.lowercaseString;
                                    if ([us containsString:@"60000002"] || [us containsString:@"180020010001247580"] || [us containsString:@"home.html"]) {
                                        continue;
                                    }
                                    if ([us containsString:@"180020010001293606"] || [us containsString:@"2060090000398301"] || [us containsString:@"monopoly"] || [us containsString:@"hsdwy"] || [us containsString:@"patrol"] || [us containsString:@"guardian"]) {
                                        [targets addObject:v];
                                    }
                                }
                            }
                        }
                    }
                    [stack addObjectsFromArray:v.subviews];
                }
            }
        }
        
        for (id target in targets) {
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, nil);
                } @catch (NSException *e) {}
            }
        }
    });
}

- (void)openMonopolyTaskPanelOnWebView {
    // 纯静默 RPC 驱动，禁用 DOM 模拟点击，彻底避免误触外链与跳转
}

- (void)claimAllVisibleMonopolyRewardsOnWebView {
    // 纯静默 RPC 驱动，禁用 DOM 模拟点击，彻底避免误触外链与跳转
}

- (void)executeAIFishScriptOnWebView:(NSString *)js {
    if (!js.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableSet *targets = [NSMutableSet set];
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        id bridge = self.aiFishBridge;
        if (bridge && bridge != self.jsBridge) {
            if ([bridge respondsToSelector:@selector(contentView)]) {
                id cv = [bridge contentView];
                if (cv && [cv respondsToSelector:evalSel]) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
                }
            }
            if ([bridge respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(webView));
                if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
            }
        }
        if (targets.count == 0) {
            NSArray *windows = [UIApplication sharedApplication].windows;
            for (UIWindow *win in windows) {
                if (!win) continue;
                NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
                while (stack.count > 0) {
                    UIView *v = stack.lastObject;
                    [stack removeLastObject];
                    if ([v respondsToSelector:evalSel]) {
                        if (!v.hidden && v.alpha > 0.01) {
                            if ([v respondsToSelector:@selector(URL)]) {
                                NSURL *u = ((id (*)(id, SEL))objc_msgSend)(v, @selector(URL));
                                if (u) {
                                    NSString *us = u.absoluteString.lowercaseString;
                                    if ([us containsString:@"60000002"] || [us containsString:@"home.html"]) continue;
                                    if ([us containsString:@"180020010001290531"] || [us containsString:@"aifish"] || [us containsString:@"antaifish"]) {
                                        [targets addObject:v];
                                    }
                                }
                            }
                        }
                    }
                    [stack addObjectsFromArray:v.subviews];
                }
            }
        }
        for (id target in targets) {
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, nil);
                } @catch (NSException *e) {}
            }
        }
    });
}

- (void)claimAllVisibleAIFishRewardsOnWebView {
    // 纯静默 RPC 驱动，禁用 DOM 模拟点击，彻底避免误触外链与跳转
}

- (void)executeRewardTaskScriptOnWebView:(NSString *)js {
    if (!js.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableSet *targets = [NSMutableSet set];
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        NSMutableArray *bridges = [NSMutableArray array];
        if (self.rewardTaskBridge) [bridges addObject:self.rewardTaskBridge];
        if (self.jsBridge && ![bridges containsObject:self.jsBridge]) [bridges addObject:self.jsBridge];
        for (id bridge in bridges) {
            if ([bridge respondsToSelector:@selector(contentView)]) {
                id cv = [bridge contentView];
                if (cv && [cv respondsToSelector:evalSel]) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
                }
            }
            if ([bridge respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(webView));
                if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
            }
        }
        if (targets.count == 0) {
            NSArray *windows = [UIApplication sharedApplication].windows;
            for (UIWindow *win in windows) {
                if (!win) continue;
                NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
                while (stack.count > 0) {
                    UIView *v = stack.lastObject;
                    [stack removeLastObject];
                    if ([v respondsToSelector:evalSel]) {
                        if (!v.hidden && v.alpha > 0.01) {
                            if ([v respondsToSelector:@selector(URL)]) {
                                NSURL *u = ((id (*)(id, SEL))objc_msgSend)(v, @selector(URL));
                                if (u) {
                                    NSString *us = u.absoluteString.lowercaseString;
                                    if ([us containsString:@"180020010001247580"] || [us containsString:@"vitality"] || [us containsString:@"reward"] || [us containsString:@"60000002"] || [us containsString:@"home.html"]) {
                                        [targets addObject:v];
                                    }
                                }
                            }
                        }
                    }
                    [stack addObjectsFromArray:v.subviews];
                }
            }
        }
        for (id target in targets) {
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, nil);
                } @catch (NSException *e) {}
            }
        }
    });
}

- (void)claimAllVisibleRewardTaskRewardsOnWebView {
    // 纯静默 RPC 驱动，彻底禁用 DOM 模拟点击，从根本上消除页面跳转与外链循环风险
}

- (void)collectFarmChickenManure {
    static NSTimeInterval lastChickenCollectTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastChickenCollectTime < 10) return;
    lastChickenCollectTime = now;
    
    [self recordStage:@"芭芭农场：正在领取庄园小鸡生产的肥料..."];
    PSDJsBridge *bridge = (self.farmBridge && self.farmBridge != self.jsBridge) ? self.farmBridge : nil;
    if (bridge) {
        NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)(now * 1000)];
        NSString *randNum = [AntForestManager getNumberRandom:15];
        NSString *url = [self effectiveUrlForBridge:bridge] ?: [self effectiveUrlForSceneCode:@"BABA_FARM"];
        
        NSString *arg1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.orchard.manure.collect\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"alipayfarm\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, randNum];
        [bridge _doFlushMessageQueue:arg1 url:url];
    }
}

- (void)signFarmDailyWithKey:(NSString *)signKey {
    static NSString *lastSignKey = nil;
    if ([lastSignKey isEqualToString:signKey]) return;
    lastSignKey = [signKey copy];
    
    [self recordStage:[NSString stringWithFormat:@"芭芭农场：正在执行每日连续签到（%@）...", signKey ?: @"今日"]];
}

#pragma mark - 蚂蚁庄园全自动模块

- (void)executeManorScriptOnWebView:(NSString *)js {
    if (!js.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableSet *targets = [NSMutableSet set];
        SEL evalSel = @selector(evaluateJavaScript:completionHandler:);
        
        // 1. 如果有绑定的 manorBridge，提取其 webView
        id mb = self.manorBridge;
        if (mb && mb != self.jsBridge) {
            if ([mb respondsToSelector:@selector(contentView)]) {
                id cv = [mb contentView];
                if (cv && [cv respondsToSelector:evalSel]) [targets addObject:cv];
                if ([cv respondsToSelector:@selector(webView)]) {
                    id wv = ((id (*)(id, SEL))objc_msgSend)(cv, @selector(webView));
                    if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
                }
            }
            if ([mb respondsToSelector:@selector(webView)]) {
                id wv = ((id (*)(id, SEL))objc_msgSend)(mb, @selector(webView));
                if (wv && [wv respondsToSelector:evalSel]) [targets addObject:wv];
            }
        }
        
        // 2. 如果 targets 为空，扫描当前显示中的庄园 WKWebView
        if (targets.count == 0) {
            NSArray *windows = [UIApplication sharedApplication].windows;
            for (UIWindow *win in windows) {
                if (!win) continue;
                NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
                while (stack.count > 0) {
                    UIView *v = stack.lastObject;
                    [stack removeLastObject];
                    if ([v respondsToSelector:evalSel]) {
                        if (!v.hidden && v.alpha > 0.01) {
                            if ([v respondsToSelector:@selector(URL)]) {
                                NSURL *u = ((id (*)(id, SEL))objc_msgSend)(v, @selector(URL));
                                if (u) {
                                    NSString *us = u.absoluteString.lowercaseString;
                                    if ([us containsString:@"60000002"] || [us containsString:@"180020010001247580"] || [us containsString:@"home.html"]) {
                                        continue;
                                    }
                                    if ([us containsString:@"66666674"] || [us containsString:@"2017090512380701"] || [us containsString:@"antfarm"] || [us containsString:@"manor"]) {
                                        [targets addObject:v];
                                    }
                                }
                            }
                        }
                    }
                    [stack addObjectsFromArray:v.subviews];
                }
            }
        }
        
        for (id target in targets) {
            if ([target respondsToSelector:evalSel]) {
                @try {
                    ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(target, evalSel, js, ^(__unused id res, __unused NSError *err) {
                    });
                } @catch (NSException *e) {}
            }
        }
    });
}

- (void)signManorDaily {
    if (!self.enableAutoManor) return;
    
    NSString *today = getCurrentDateString();
    NSString *lastSignDate = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastManorSignDate"];
    if ([lastSignDate isEqualToString:today]) {
        return;
    }
    
    [self recordStage:@"蚂蚁庄园：检测到今日未签到，正在自动签到领 180g 饲料..."];
    
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (bridge) {
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
        NSString *randNum = [AntForestManager getNumberRandom:15];
        NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
        
        // 真实标准庄园签到底层 RPC: com.alipay.antfarm.sign
        NSString *signArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.sign\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, randNum];
        [bridge _doFlushMessageQueue:signArg url:url];
    }
    
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){"
     "  if(!el)return false;"
     "  try{"
     "    const r=el.getBoundingClientRect();"
     "    if(r.width===0&&r.height===0)return false;"
     "    const x=r.left+r.width/2,y=r.top+r.height/2;"
     "    const opts={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y};"
     "    try{el.dispatchEvent(new PointerEvent('pointerdown',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mousedown',opts));}catch(e){}"
     "    try{"
     "      const t=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[t],targetTouches:[t],changedTouches:[t]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new PointerEvent('pointerup',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mouseup',opts));}catch(e){}"
     "    try{"
     "      const te=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[te]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('click',opts));}catch(e){}"
     "    try{el.click();}catch(e){}"
     "    return true;"
     "  }catch(e){try{el.click();return true;}catch(e2){return false;}}"
     "}"
     "const all=Array.from(document.querySelectorAll('*'));"
     "for(const el of all){"
     "  if(el.tagName==='A' || (el.closest && el.closest('a[href]'))) continue;"
     "  const t=(el.innerText||el.textContent||'').trim();"
     "  if(t==='签到'||t==='点击签到'||t==='今日签到'||t==='签到领饲料'||t.includes('签到领饲料')){"
     "    triggerClick(el.closest('button,[role=\"button\"],[class*=\"btn\"]')||el);"
     "    break;"
     "  }"
     "}"
     "setTimeout(()=>{"
     "  const close=Array.from(document.querySelectorAll('button,[role=\"button\"],[class*=\"btn\"],div,span'))"
     "    .find(c=>{"
     "      if(c.tagName==='A' || (c.closest && c.closest('a[href]'))) return false;"
     "      const ct=(c.innerText||'').trim();"
     "      return ct==='开心收下'||ct==='我知道了'||ct==='收下饲料'||ct==='好的';"
     "    });"
     "  if(close)triggerClick(close);"
     "},600);"
     "}catch(e){console.error(e);}})();"];
}

- (void)executeClassroomAnswerScript {
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "const QA_DB=["
     "{k:'退避三舍',a:'九十里'},{k:'烂醉如泥',a:'一种虫子'},{k:'宣笔',a:'宣州'},{k:'秋冻',a:'并不是'},"
     "{k:'企鹅有翅膀',a:'有'},{k:'奶皮',a:'脂肪和蛋白质'},{k:'猫咪胡子',a:'感知'},{k:'美轮美奂',a:'高大华美'},"
     "{k:'弱冠',a:'20岁'},{k:'执子之手',a:'战友情'},{k:'忘忧草',a:'萱草'},{k:'目无全牛',a:'技艺'},"
     "{k:'小鸡也是有耳朵',a:'当然有'},{k:'促织',a:'蟋蟀'},{k:'东道主',a:'方向'},{k:'单腿站立',a:'减少热量'},"
     "{k:'海中霸王',a:'虎鲸'},{k:'司空见惯',a:'官职'},{k:'生辰八字',a:'八个字'},{k:'初出茅庐',a:'草房'},"
     "{k:'立夏',a:'夏季'},{k:'兰亭序',a:'王羲之'},{k:'向日葵成熟后头',a:'花盘太重'},{k:'蹴鞠',a:'足球'},"
     "{k:'小鸡的羽毛能防水',a:'不能'},{k:'纨绔子弟',a:'细绢'},{k:'电热毯',a:'睡前关闭'},{k:'五花八门',a:'兵法'},"
     "{k:'海中牛奶',a:'牡蛎'},{k:'七月流火',a:'恒星'},{k:'六艺',a:'驾驭'},{k:'海星有眼睛',a:'有'},"
     "{k:'逆风',a:'增加升力'},{k:'炙手可热',a:'权势'},{k:'三秋',a:'三个季度'},{k:'三宝殿',a:'佛教'},"
     "{k:'吃小石子',a:'帮助消化'},{k:'花中君子',a:'竹'},{k:'千金小姐',a:'男'},{k:'打哈欠',a:'真会'},"
     "{k:'冰皮月饼',a:'不用烘烤'},{k:'落汤鸡',a:'尾脂腺'},{k:'信手拈来',a:'随手'},{k:'骨骼数量',a:'会'},"
     "{k:'弄璋',a:'男孩'},{k:'弄瓦',a:'女孩'},{k:'汗流浃背',a:'大臣'},{k:'梁上君子',a:'窃贼'},"
     "{k:'银子',a:'并不是'},{k:'蜗牛',a:'黏液'},{k:'吃太咸',a:'多喝水'},{k:'昙花一现',a:'晚上'},"
     "{k:'兔子眼睛',a:'血液'},{k:'藕断丝连',a:'导管'},{k:'金榜题名',a:'进士'},{k:'阳春白雪',a:'高雅'},"
     "{k:'下里巴人',a:'民间'},{k:'桃李满天下',a:'学生'},{k:'白发三千丈',a:'夸张'},{k:'红娘',a:'西厢记'},"
     "{k:'豆蔻年华',a:'13'},{k:'及笄',a:'15'},{k:'而立',a:'30'},{k:'不惑',a:'40'},"
     "{k:'知天命',a:'50'},{k:'耳顺',a:'60'},{k:'古稀',a:'70'},{k:'期颐',a:'100'},"
     "{k:'大腹便便',a:'肚子'},{k:'金针菇',a:'真菌'},{k:'皮蛋',a:'鸭蛋'},{k:'松花蛋',a:'鸭蛋'},"
     "{k:'哈密瓜',a:'新疆'},{k:'吐鲁番',a:'葡萄'},{k:'文房四宝',a:'笔墨纸砚'},{k:'岁寒三友',a:'松竹梅'},"
     "{k:'出水芙蓉',a:'荷花'},{k:'国色天香',a:'牡丹'},{k:'破釜沉舟',a:'巨鹿'},{k:'草船借箭',a:'赤壁'},"
     "{k:'负荆请罪',a:'廉颇'},{k:'完璧归赵',a:'蔺相如'},{k:'望梅止渴',a:'曹操'},{k:'三顾茅庐',a:'刘备'},"
     "{k:'指鹿为马',a:'赵高'},{k:'四面楚歌',a:'项羽'},{k:'背水一战',a:'韩信'},{k:'煮豆燃萁',a:'曹植'},"
     "{k:'入木三分',a:'王羲之'},{k:'闻鸡起舞',a:'祖逖'},{k:'程门立雪',a:'杨时'},{k:'东施效颦',a:'西施'},"
     "{k:'守株待兔',a:'侥幸'},{k:'掩耳盗铃',a:'自欺欺人'},{k:'拔苗助长',a:'急于求成'},{k:'刻舟求剑',a:'拘泥'},"
     "{k:'滥竽充数',a:'南郭先生'},{k:'买椟还珠',a:'取舍不当'},{k:'杯弓蛇影',a:'疑神疑鬼'},{k:'狐假虎威',a:'借别人威势'}"
     "];"
     "function triggerClick(el){"
     "  if(!el)return;"
     "  try{"
     "    const r=el.getBoundingClientRect();"
     "    const x=r.left+r.width/2,y=r.top+r.height/2;"
     "    const opts={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y};"
     "    try{el.dispatchEvent(new PointerEvent('pointerdown',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mousedown',opts));}catch(e){}"
     "    try{"
     "      const t=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[t],targetTouches:[t],changedTouches:[t]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new PointerEvent('pointerup',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mouseup',opts));}catch(e){}"
     "    try{"
     "      const te=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[te]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('click',opts));}catch(e){}"
     "    try{el.click();}catch(e){}"
     "  }catch(e){try{el.click();}catch(e2){}}"
     "}"
     "const rewardBtns=Array.from(document.querySelectorAll('button,a,[role=\"button\"],[class*=\"btn\"],div,span'))"
     "  .filter(el=>{"
     "    const t=(el.innerText||el.textContent||'').trim();"
     "    return t==='去领取'||t==='开心收下'||t==='领取饲料'||t==='收下饲料'||t==='我知道了'||t==='去拿饲料';"
     "  });"
     "if(rewardBtns.length>0){"
     "  triggerClick(rewardBtns[0]);"
     "  console.log('[AntForestPort] Manor Classroom reward claimed');"
     "  return;"
     "}"
     "let qText='';"
     "let qEl=null;"
     "const allElements=Array.from(document.querySelectorAll('*'));"
     "for(const el of allElements){"
     "  if(el.children.length===0){"
     "    const t=(el.innerText||el.textContent||'').trim();"
     "    if((t.includes('？')||t.includes('?')||t.includes('猜一猜')||t.includes('下列')||t.includes('考考你')||t.includes('通常情况下')||t.includes('成语'))&&t.length>=6&&t.length<=120){"
     "      qText=t;qEl=el;break;"
     "    }"
     "  }"
     "}"
     "if(qText){"
     "  const parentContainer=qEl.closest('[class*=\"content\"],[class*=\"modal\"],[class*=\"dialog\"],[class*=\"card\"],div')||qEl.parentElement?.parentElement||document.body;"
     "  const candidateOptions=Array.from(parentContainer.querySelectorAll('button,[role=\"button\"],[class*=\"option\"],[class*=\"answer\"],[class*=\"btn\"],div'))"
     "    .filter(el=>{"
     "      if(el.children.length>2)return false;"
     "      const t=(el.innerText||el.textContent||'').trim();"
     "      if(t===qText||t.length===0||t.length>35)return false;"
     "      if(t.includes('小课堂')||t.includes('饲料')||t.includes('知道了')||t.includes('关闭')||t.includes('规则'))return false;"
     "      const rect=el.getBoundingClientRect();"
     "      return rect.width>40&&rect.height>18&&rect.height<140;"
     "    });"
     "  const uniqueOptions=[];"
     "  const seenTexts=new Set();"
     "  for(const opt of candidateOptions){"
     "    const t=(opt.innerText||opt.textContent||'').trim();"
     "    if(!seenTexts.has(t)&&t.length>=1){"
     "      seenTexts.add(t);uniqueOptions.push({el:opt,text:t});"
     "    }"
     "  }"
     "  if(uniqueOptions.length>=2&&uniqueOptions.length<=4){"
     "    let bestMatch=null;"
     "    for(const item of QA_DB){"
     "      if(qText.includes(item.k)){bestMatch=item;break;}"
     "    }"
     "    let selectedOption=null;"
     "    if(bestMatch){"
     "      for(const opt of uniqueOptions){"
     "        if(opt.text.includes(bestMatch.a)||bestMatch.a.includes(opt.text)){"
     "          selectedOption=opt;break;"
     "        }"
     "      }"
     "    }"
     "    if(!selectedOption){"
     "      selectedOption=uniqueOptions.find(o=>o.text.includes('正确')||o.text.includes('是的')||o.text.includes('可以')||o.text.includes('有'))||uniqueOptions[0];"
     "    }"
     "    if(selectedOption){"
     "      triggerClick(selectedOption.el);"
     "      console.log('[AntForestPort] Selected Manor option: '+selectedOption.text);"
     "      setTimeout(()=>{"
     "        const claim=Array.from(document.querySelectorAll('button,a,[role=\"button\"],[class*=\"btn\"],div,span'))"
     "          .find(el=>{"
     "            const t=(el.innerText||el.textContent||'').trim();"
     "            return t==='去领取'||t==='开心收下'||t==='领取饲料'||t==='收下饲料'||t==='我知道了';"
     "          });"
     "        if(claim)triggerClick(claim);"
     "      },800);"
     "    }"
     "  }"
     "}"
     "}catch(e){console.error(e);}})();"];
    
    NSString *today = getCurrentDateString();
    [[NSUserDefaults standardUserDefaults] setObject:today forKey:@"lastManorAnswerDate"];
    [self recordStage:@"蚂蚁庄园：庄园小课堂答题已提交（稳拿 180g 饲料）"];
}

- (void)answerManorClassroomQuestion {
    if (!self.enableAutoManor) return;
    
    NSString *today = getCurrentDateString();
    NSString *lastAnswerDate = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastManorAnswerDate"];
    if ([lastAnswerDate isEqualToString:today]) {
        return;
    }
    
    [self recordStage:@"蚂蚁庄园：正在进入庄园小课堂自动答题（稳拿180g饲料）..."];
    
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){if(!el)return;try{el.click();}catch(e){}}"
     "const all=Array.from(document.querySelectorAll('*'));"
     "for(const el of all){"
     "  const t=(el.innerText||el.getAttribute('aria-label')||'').trim();"
     "  if((t==='庄园小课堂'||t==='小课堂'||t.includes('庄园小课堂'))&&el.children.length<=1){"
     "    triggerClick(el.closest('button,a,[role=\"button\"],[class*=\"btn\"]')||el);"
     "    break;"
     "  }"
     "}"
     "}catch(e){console.error(e);}})();"];
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self executeClassroomAnswerScript];
    });
}

- (void)executeManorTaskProcessScript {
    // 纯静默弹窗关闭兜底：仅关闭全局奖励弹窗（如“开心收下”、“我知道了”、“确认”），严禁触碰任务列表或任何跳转链接
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){if(!el)return;try{el.click();}catch(e){}}"
     "const modals=Array.from(document.querySelectorAll('[role=\"dialog\"],.ant-modal,[class*=\"modal\"],[class*=\"popup\"],[class*=\"dialog\"],[class*=\"pop-window\"]'));"
     "for(const m of modals){"
     "  const btns=Array.from(m.querySelectorAll('button,[role=\"button\"],[class*=\"btn\"],div,span'));"
     "  for(const b of btns){"
     "    if(b.tagName==='A'||(b.closest&&b.closest('a[href]'))) continue;"
     "    const t=(b.innerText||b.textContent||'').trim();"
     "    if(t==='开心收下'||t==='我知道了'||t==='好的'||t==='确认'||t==='确定'||t==='收下'||t==='明白'){"
     "      triggerClick(b);break;"
     "    }"
     "  }"
     "}"
     "}catch(e){console.error(e);}})();"];
}

- (void)openManorTaskPanelOnWebView {
    if (!self.enableAutoManor) return;
    
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){"
     "  if(!el)return false;"
     "  try{"
     "    const r=el.getBoundingClientRect();"
     "    if(r.width===0&&r.height===0)return false;"
     "    const x=r.left+r.width/2,y=r.top+r.height/2;"
     "    const opts={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y};"
     "    try{el.dispatchEvent(new PointerEvent('pointerdown',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mousedown',opts));}catch(e){}"
     "    try{"
     "      const t=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[t],targetTouches:[t],changedTouches:[t]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new PointerEvent('pointerup',opts));}catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('mouseup',opts));}catch(e){}"
     "    try{"
     "      const te=new Touch({identifier:Date.now(),target:el,clientX:x,clientY:y});"
     "      el.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[te]}));"
     "    }catch(e){}"
     "    try{el.dispatchEvent(new MouseEvent('click',opts));}catch(e){}"
     "    try{el.click();}catch(e){}"
     "    return true;"
     "  }catch(e){try{el.click();return true;}catch(e2){return false;}}"
     "}"
     "function findAndClick(){"
     "  const all=Array.from(document.querySelectorAll('*'));"
     "  for(const el of all){"
     "    const txt=(el.innerText||el.textContent||el.getAttribute('aria-label')||'').trim().replace(/\\s+/g,'');"
     "    if(txt==='领饲料'||txt==='赚饲料'||txt==='做任务领饲料'||txt==='集饲料'||txt==='领饲料任务'){"
     "      const target=el.closest('button,[role=button],div[class*=btn],div[class*=button],div[class*=feed]')||el;"
     "      if(triggerClick(target)){"
     "        console.log('[AntForestPort] Clicked manor task panel button:',txt);"
     "        return true;"
     "      }"
     "    }"
     "  }"
     "  return false;"
     "}"
     "findAndClick();"
     "}catch(e){}})();"];
}

- (void)closeManorTaskPanelOnWebView {
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){if(!el)return;try{el.click();}catch(e){}}"
     "const mask=document.querySelector('.ant-drawer-mask,[class*=\"mask\"],[class*=\"overlay\"]');"
     "if(mask){triggerClick(mask);}"
     "const pt=document.elementFromPoint(window.innerWidth*0.5,window.innerHeight*0.12);"
     "if(pt&&pt!==document.body&&pt!==document.documentElement){triggerClick(pt);}"
     "const closeBtns=Array.from(document.querySelectorAll('.ant-drawer-close,[aria-label*=\"关闭\"],[class*=\"close\"],button'));"
     "for(const b of closeBtns){"
     "  const cls=(b.className||'').toLowerCase();"
     "  const txt=(b.innerText||'').trim();"
     "  if(cls.includes('close')||txt==='×'||txt==='✕'||txt==='关闭'){"
     "    triggerClick(b);break;"
     "  }"
     "}"
     "try{window.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',code:'Escape',keyCode:27,bubbles:true}));}catch(e){}"
     "}catch(e){}})();"];
}

- (void)queryManorTaskList {
    if (!self.enableAutoManor) return;
    // 庄园常规推广任务服务端不支持RPC直接调用，无需强行呼出抽屉面板打扰用户
}

- (void)finishManorTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title {
    if (!self.enableAutoManor || !taskType.length) return;
    [self doManorFarmTaskWithBizKey:taskType];
}

- (void)receiveManorTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName {
    if (!self.enableAutoManor || !taskType.length) return;
    [self receiveManorFarmTaskAwardWithTaskId:taskType title:title];
}

- (void)queryManorFarmTasks {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoManor) return;
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
    NSString *taskArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.listFarmTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", timeStamp, randNum];
    [bridge _doFlushMessageQueue:taskArg url:url];
}

- (void)doManorFarmTaskWithBizKey:(NSString *)bizKey {
    if (!self.enableAutoManor || !bizKey.length) return;
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
    NSString *doTaskArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.doFarmTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizKey\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", bizKey, timeStamp, randNum];
    [bridge _doFlushMessageQueue:doTaskArg url:url];
}

- (void)receiveManorFarmTaskAwardWithTaskId:(NSString *)taskId title:(NSString *)title {
    if (!self.enableAutoManor || !taskId.length) return;
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
    NSString *claimArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.receiveFarmTaskAward\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"taskId\":\"%@\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", taskId, timeStamp, randNum];
    [bridge _doFlushMessageQueue:claimArg url:url];
    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：已提交领取“%@”（饲料奖励）...", title ?: taskId]];
}

- (void)handleManorTaskList:(NSArray *)taskList {
    if (!isWithinTaskActiveHours()) return;
    if (!self.enableAutoManor || !taskList.count) return;
    
    static NSTimeInterval lastProcessTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastProcessTime < 4.0) return;
    lastProcessTime = now;
    
    initDailyTaskCache();
    
    NSInteger taskDelayIndex = 0;
    NSInteger currentStock = self.lastManorFoodStock;
    NSInteger limit = self.lastManorFoodStockLimit > 0 ? self.lastManorFoodStockLimit : 1800;
    
    for (NSDictionary *task in taskList) {
        if (![task isKindOfClass:NSDictionary.class]) continue;
        NSString *bizKey = task[@"bizKey"] ?: @"";
        NSString *taskId = task[@"taskId"] ?: @"";
        NSString *status = task[@"taskStatus"] ?: @"";
        NSString *title = task[@"title"] ?: (bizKey.length ? bizKey : taskId);
        NSString *mode = task[@"taskMode"] ?: @"";
        NSInteger award = [task[@"awardCount"] integerValue] ?: ([task[@"canReceiveAwardCount"] integerValue] ?: 90);
        
        if ([status isEqualToString:@"RECEIVED"]) {
            if ([bizKey isEqualToString:@"ANSWER"]) {
                NSString *today = getCurrentDateString();
                [[NSUserDefaults standardUserDefaults] setObject:today forKey:@"lastManorAnswerDate"];
            }
            continue;
        }
        
        if ([status isEqualToString:@"FINISHED"]) {
            if (taskId.length) {
                // 如果当前存量已达上限，或领取本项会导致超出上限溢出被吞，坚决不盲目领取！
                if ((currentStock >= limit && limit > 0) || (limit > 0 && currentStock + award > limit)) {
                    static NSTimeInterval lastFullLogTime = 0;
                    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                    if (now - lastFullLogTime > 60) {
                        lastFullLogTime = now;
                        [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：饲料背包已满或将溢出（当前 %ldg/%ldg，待领 %ldg），暂不领取“%@”，待小鸡进食后再领", (long)currentStock, (long)limit, (long)award, title]];
                    }
                    continue;
                }
                NSString *claimKey = [NSString stringWithFormat:@"ANTFARM_CLAIM_TASK:%@", taskId];
                if (![gDailyCompletedTasks containsObject:claimKey]) {
                    [gDailyCompletedTasks addObject:claimKey];
                    saveDailyTaskCache();
                    // 立即预累加虚拟存量，防止同批次后续任务并发领取造成溢出浪费
                    currentStock += award;
                    self.lastManorFoodStock = currentStock;
                    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：发现已完成任务“%@”，正在领取 %ldg 饲料（预估容量 %ldg/%ldg）...", title, (long)award, (long)currentStock, (long)limit]];
                    [self receiveManorFarmTaskAwardWithTaskId:taskId title:title];
                }
            }
            continue;
        }
        
        if ([status isEqualToString:@"TODO"]) {
            if ([bizKey isEqualToString:@"ANSWER"]) {
                NSString *today = getCurrentDateString();
                NSString *lastAnswerDate = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastManorAnswerDate"];
                if (![lastAnswerDate isEqualToString:today]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                        [self answerManorClassroomQuestion];
                    });
                }
                continue;
            }
            
            // 过滤捐款、支付、理财等需真实出资的任务，严禁自动化盲目调用
            NSString *desc = task[@"desc"] ?: task[@"taskDesc"] ?: @"";
            NSString *cat = task[@"categorizationSecondLevel"] ?: @"";
            if ([cat isEqualToString:@"Public_Welfare_Behavior"] ||
                [bizKey containsString:@"DONATE"] || [bizKey containsString:@"DONATION"] ||
                [bizKey containsString:@"PAY"] || [bizKey containsString:@"PURCHASE"] ||
                [bizKey containsString:@"ZhangDanTZ"] || [title containsString:@"信用卡"] ||
                [bizKey isEqualToString:@"JINGTAN_FEED_FISH"] ||
                [desc containsString:@"捐"] || [desc containsString:@"付款"] || [desc containsString:@"支付"] || [desc containsString:@"实付"]) {
                continue;
            }
            
            // 过滤纯游戏玩局类、跨 App 外链及非浏览类系统任务，杜绝无意义的高频轰炸触发庄园风控
            if ([cat isEqualToString:@"Game"] || [cat isEqualToString:@"Game_Charge"] ||
                [title containsString:@"快手"] || [title containsString:@"美团"] ||
                [title containsString:@"今日头条"] || [title containsString:@"旧衣回收"] ||
                [title containsString:@"外卖"] || [title containsString:@"淘宝闪购"] ||
                [title containsString:@"淘宝视频"] || [title containsString:@"雇佣小鸡"] ||
                [title containsString:@"小鸡厨房"] || [title containsString:@"做美食"] ||
                [title containsString:@"抽抽乐"] || [title containsString:@"家庭新活动"] ||
                [title containsString:@"金豆"] || [title containsString:@"借呗"] || [title containsString:@"花呗"]) {
                continue;
            }
            
            // 针对 VIEW 或 TRIGGER 模式的纯端内安全浏览任务进行低频串行触发（间隔 1.8 秒，单轮最多 4 个，杜绝风控）
            if ([mode isEqualToString:@"VIEW"] || [mode isEqualToString:@"TRIGGER"]) {
                if (taskDelayIndex >= 4) continue;
                NSString *taskKey = [NSString stringWithFormat:@"ANTFARM_FOOD_TASK:%@", bizKey];
                if (![gDailyCompletedTasks containsObject:taskKey]) {
                    [gDailyCompletedTasks addObject:taskKey];
                    saveDailyTaskCache();
                    NSString *tTitle = [title copy];
                    NSString *tBizKey = [bizKey copy];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((taskDelayIndex * 1800 + 500) * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                        [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：正在完成浏览任务“%@”...", tTitle]];
                        [self doManorFarmTaskWithBizKey:tBizKey];
                    });
                    taskDelayIndex++;
                }
            }
        }
    }
    
    // 如果有触发的任务，延时后重新查询任务列表，以便自动检测到 FINISHED 并领取饲料入包
    if (taskDelayIndex > 0) {
        int64_t refreshDelay = (int64_t)((taskDelayIndex * 1800 + 3000) * NSEC_PER_MSEC);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, refreshDelay), dispatch_get_main_queue(), ^{
            [self queryManorFarmTasks];
        });
    }
}

- (void)runManorTasks {
    if (!self.enableAutoManor) return;
    [self queryManorFarmTasks];
    [self executeManorTaskProcessScript];
}

@synthesize friendsRank = _friendsRank;

- (NSMutableDictionary *)friendsRank {
    if (!_friendsRank || !_friendsRank.count) {
        if (!_friendsRank) {
            _friendsRank = [NSMutableDictionary dictionary];
        }
        NSData *data = [[NSUserDefaults standardUserDefaults] objectForKey:@"cachedFriendsRank"];
        if (data) {
            @try {
                NSError *error = nil;
                NSSet *classes = [NSSet setWithArray:@[NSDictionary.class, NSString.class, NSNumber.class]];
                NSDictionary *cached = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:&error];
                if (!cached) {
                    cached = [NSKeyedUnarchiver unarchiveObjectWithData:data];
                }
                if ([cached isKindOfClass:NSDictionary.class] && cached.count) {
                    [_friendsRank addEntriesFromDictionary:cached];
                }
            } @catch (__unused NSException *e) {}
        }
    }
    return _friendsRank;
}

- (void)setFriendsRank:(NSMutableDictionary *)friendsRank {
    _friendsRank = friendsRank ?: [NSMutableDictionary dictionary];
}

@synthesize friendsName = _friendsName;

- (NSMutableDictionary *)friendsName {
    if (!_friendsName || !_friendsName.count) {
        if (!_friendsName) {
            _friendsName = [NSMutableDictionary dictionary];
        }
        NSData *data = [[NSUserDefaults standardUserDefaults] objectForKey:@"friendsName"];
        if (data) {
            @try {
                NSError *error = nil;
                NSSet *classes = [NSSet setWithArray:@[NSDictionary.class, NSArray.class, NSString.class, NSNumber.class]];
                NSDictionary *cached = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:&error];
                if (!cached) {
                    cached = [NSKeyedUnarchiver unarchiveObjectWithData:data];
                }
                if ([cached isKindOfClass:NSDictionary.class] && cached.count) {
                    [_friendsName addEntriesFromDictionary:cached];
                }
            } @catch (__unused NSException *e) {}
        }
    }
    return _friendsName;
}

- (void)setFriendsName:(NSMutableDictionary *)friendsName {
    _friendsName = friendsName ?: [NSMutableDictionary dictionary];
}

@synthesize myUserId = _myUserId;

- (NSString *)myUserId {
    if (_myUserId.length) return _myUserId;
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"];
    if (saved.length) {
        _myUserId = [saved copy];
        return _myUserId;
    }
    return nil;
}

- (void)setMyUserId:(NSString *)myUserId {
    if (![myUserId isKindOfClass:NSString.class] || !myUserId.length) return;
    _myUserId = [myUserId copy];
    [[NSUserDefaults standardUserDefaults] setObject:_myUserId forKey:@"lastKnownUserId"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

@synthesize lastManorFarmId = _lastManorFarmId;

- (NSString *)lastManorFarmId {
    if (_lastManorFarmId.length) return _lastManorFarmId;
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"antforest_lastManorFarmId"];
    if (saved.length) {
        _lastManorFarmId = [saved copy];
        return _lastManorFarmId;
    }
    return nil;
}

- (void)setLastManorFarmId:(NSString *)lastManorFarmId {
    _lastManorFarmId = [lastManorFarmId copy];
    if (_lastManorFarmId.length) {
        [[NSUserDefaults standardUserDefaults] setObject:_lastManorFarmId forKey:@"antforest_lastManorFarmId"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

@synthesize lastManorFoodStock = _lastManorFoodStock;

- (NSInteger)lastManorFoodStock {
    if (_lastManorFoodStock > 0) return _lastManorFoodStock;
    NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:@"antforest_lastManorFoodStock"];
    if (saved > 0) {
        _lastManorFoodStock = saved;
        return _lastManorFoodStock;
    }
    return _lastManorFoodStock;
}

- (void)setLastManorFoodStock:(NSInteger)lastManorFoodStock {
    _lastManorFoodStock = lastManorFoodStock;
    if (lastManorFoodStock >= 0) {
        [[NSUserDefaults standardUserDefaults] setInteger:lastManorFoodStock forKey:@"antforest_lastManorFoodStock"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

@synthesize lastManorFoodStockLimit = _lastManorFoodStockLimit;

- (NSInteger)lastManorFoodStockLimit {
    if (_lastManorFoodStockLimit > 0) return _lastManorFoodStockLimit;
    NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:@"antforest_lastManorFoodStockLimit"];
    if (saved > 0) {
        _lastManorFoodStockLimit = saved;
        return _lastManorFoodStockLimit;
    }
    return 1800;
}

- (void)setLastManorFoodStockLimit:(NSInteger)lastManorFoodStockLimit {
    _lastManorFoodStockLimit = lastManorFoodStockLimit;
    if (lastManorFoodStockLimit > 0) {
        [[NSUserDefaults standardUserDefaults] setInteger:lastManorFoodStockLimit forKey:@"antforest_lastManorFoodStockLimit"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

static NSTimeInterval sLastManorSubFarmReceivedAt = 0;

- (void)syncManorAnimalStatus {
    if (!self.enableAutoManor) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSString *uid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *farmId = self.lastManorFarmId ?: @"";
    if (!farmId.length && uid.length) {
        farmId = [uid stringByAppendingString:uid];
    }
    NSString *url = [self effectiveManorUrlForBridge:bridge];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *syncArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.syncAnimalStatus\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"farmId\":\"%@\",\"operType\":\"FEEDSYNC\",\"queryFoodStockInfo\":true,\"recall\":false,\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"userId\":\"%@\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_sync_%@.%@\"}]", farmId ?: @"", uid ?: @"", ts, [AntForestManager getNumberRandom:15]];
    [self safeFlushBridge:bridge message:syncArg url:url];
}

- (void)enterManorFarm {
    if (!self.enableAutoManor) return;
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (!bridge) return;
    
    NSString *uid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *farmId = self.lastManorFarmId ?: @"";
    if (uid.length && farmId.length && ![farmId containsString:uid]) {
        farmId = @"";
        self.lastManorFarmId = @"";
    }
    if (!uid.length && farmId.length > 2) {
        uid = [farmId substringFromIndex:farmId.length / 2];
    }
    
    NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *shareUniqueId = [NSString stringWithFormat:@"%@_%@", timeStamp, uid ?: @""];
    NSTimeInterval sentAt = now;
    
    // 对齐 Sesame-GR AntFarmRpcCall.enterFarm("", uid)：森林页后台使用 source=ANTFOREST + shareUniqueId，不再带无效的 cityAdCode=000000
    NSString *enterArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.enterFarm\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalId\":\"\",\"bizCode\":\"\",\"farmId\":\"\",\"gotoneScene\":\"\",\"gotoneTemplateId\":\"\",\"groupId\":\"\",\"growthExtInfo\":\"\",\"inviteUserId\":\"\",\"masterFarmId\":\"\",\"queryLastRecordNum\":true,\"recall\":false,\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"shareId\":\"\",\"shareUniqueId\":\"%@\",\"source\":\"ANTFOREST\",\"starFarmId\":\"\",\"subBizCode\":\"\",\"touchRecordId\":\"\",\"userId\":\"%@\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_enter_%@.%@\"}]", shareUniqueId, uid ?: @"", timeStamp, randNum];
    [self safeFlushBridge:bridge message:enterArg url:url];
    
    // 兜底保障：若 2.2s 内 enterFarm 未返回 subFarmVO，立即补发已验证100%成功的 syncAnimalStatus(queryFoodStockInfo=true) 拉取完整饭盆/小鸡/偷吃状态
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (sLastManorSubFarmReceivedAt < sentAt) {
            [self syncManorAnimalStatus];
        }
    });
}

- (void)feedManorChicken {
    if (!self.enableAutoManor) return;
    if (self.isManorChickenEating) {
        [self recordStage:@"蚂蚁庄园：小鸡当前正在进食中，暂无需投喂"];
        return;
    }
    
    static NSTimeInterval lastFeedTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastFeedTime < 4.0) return;
    lastFeedTime = now;
    
    // 1. 投喂前，若处于庄园页面则先关闭抽屉面板
    if (self.manorBridge && self.manorBridge != self.jsBridge) {
        [self closeManorTaskPanelOnWebView];
    }
    
    [self recordStage:@"蚂蚁庄园：正在投喂小鸡（180g 饲料）..."];
    
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (bridge) {
        NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
        NSString *randNum = [AntForestManager getNumberRandom:15];
        NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
        
        NSString *farmId = self.lastManorFarmId ?: @"";
        // 真实标准底层 RPC: com.alipay.antfarm.feedAnimal
        NSString *feedArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.feedAnimal\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalType\":\"CHICK\",\"canMock\":true,\"farmId\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", farmId ?: @"", timeStamp, randNum];
        [bridge _doFlushMessageQueue:feedArg url:url];
        
        // 真实标准底层状态同步: com.alipay.antfarm.syncAnimalStatus
        NSString *syncUserId = self.myUserId;
        if (!syncUserId.length && farmId.length > 2) {
            syncUserId = [farmId substringFromIndex:farmId.length / 2];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            NSString *syncArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.syncAnimalStatus\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"farmId\":\"%@\",\"operType\":\"FEEDSYNC\",\"queryFoodStockInfo\":false,\"recall\":false,\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"userId\":\"%@\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", farmId ?: @"", syncUserId ?: @"", [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)], [AntForestManager getNumberRandom:15]];
            [bridge _doFlushMessageQueue:syncArg url:url];
        });
        
        if (!farmId.length) {
            // 没有 farmId 时触发一次 enterManorFarm 以便探明 farmId 并拉取最新主页状态
            [self enterManorFarm];
        }
    }
    
    // 2. 界面触控模拟：针对 Canvas 与饲料袋精准投喂
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self executeManorScriptOnWebView:@"(()=>{try{"
         "function sendTouch(target, type, x, y){"
         "  if(!target) return;"
         "  let t = null;"
         "  try{"
         "    t = new Touch({identifier:Date.now(), target:target, clientX:x, clientY:y, pageX:x, pageY:y, screenX:x, screenY:y, radiusX:15, radiusY:15});"
         "  }catch(e){}"
         "  if(!t && document.createTouch){"
         "    try{ t = document.createTouch(window, target, 1, x, y, x, y); }catch(e){}"
         "  }"
         "  if(t){"
         "    try{"
         "      const evt = new TouchEvent(type, {bubbles:true, cancelable:true, view:window, touches:(type==='touchend'?[]:[t]), targetTouches:(type==='touchend'?[]:[t]), changedTouches:[t]});"
         "      target.dispatchEvent(evt);"
         "    }catch(e){"
         "      if(document.createTouchList){"
         "        try{"
         "          const evt = document.createEvent('TouchEvent');"
         "          const touchList = (type==='touchend'?document.createTouchList():document.createTouchList(t));"
         "          evt.initTouchEvent(type, true, true, window, 0, 0, 0, x, y, false, false, false, false, touchList, touchList, document.createTouchList(t), 1, 0);"
         "          target.dispatchEvent(evt);"
         "        }catch(ee){}"
         "      }"
         "    }"
         "  }"
         "  try{"
         "    const opts = {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y, button:0};"
         "    if(type==='touchstart'){"
         "      target.dispatchEvent(new PointerEvent('pointerdown', opts));"
         "      target.dispatchEvent(new MouseEvent('mousedown', opts));"
         "    } else if(type==='touchend'){"
         "      target.dispatchEvent(new PointerEvent('pointerup', opts));"
         "      target.dispatchEvent(new MouseEvent('mouseup', opts));"
         "      target.dispatchEvent(new MouseEvent('click', opts));"
         "      try{ target.click(); }catch(ce){}"
         "    }"
         "  }catch(e){}"
         "}"
         "const W = window.innerWidth, H = window.innerHeight;"
         "const bagX = W * 0.86, bagY = H * 0.90;"
         "const bowlX = W * 0.58, bowlY = H * 0.72;"
         "const canvas = document.querySelector('canvas') || document.body;"
         "const elAtBag = document.elementFromPoint(bagX, bagY) || canvas;"
         "const isInsideDrawer = elAtBag.closest && elAtBag.closest('.ant-drawer, [class*=\"drawer\"], [class*=\"task\"]');"
         "if(!isInsideDrawer){"
         "  // A. 模拟点击饲料袋"
         "  sendTouch(elAtBag, 'touchstart', bagX, bagY);"
         "  setTimeout(()=>{ sendTouch(elAtBag, 'touchend', bagX, bagY); }, 80);"
         "  // B. 模拟将饲料袋拖拽至饭盆"
         "  setTimeout(()=>{"
         "    sendTouch(canvas, 'touchstart', bagX, bagY);"
         "    setTimeout(()=>{"
         "      sendTouch(canvas, 'touchmove', (bagX+bowlX)/2, (bagY+bowlY)/2);"
         "      setTimeout(()=>{"
         "        sendTouch(canvas, 'touchmove', bowlX, bowlY);"
         "        setTimeout(()=>{"
         "          sendTouch(canvas, 'touchend', bowlX, bowlY);"
         "        }, 60);"
         "      }, 60);"
         "    }, 60);"
         "  }, 200);"
         "}"
         "// C. 查找是否有独立的饲料袋 DOM（严格排除抽屉、弹窗与跳转链接）"
         "const all = Array.from(document.querySelectorAll('*'));"
         "for(const el of all){"
         "  if(el.closest && el.closest('.ant-drawer, [class*=\"drawer\"], [class*=\"modal\"], [class*=\"dialog\"], [class*=\"task\"], [role=\"dialog\"], ul, ol')) continue;"
         "  if(el.tagName==='A' || (el.closest && el.closest('a[href]'))) continue;"
         "  const r = el.getBoundingClientRect();"
         "  if(r.width>0 && r.height>0 && r.top > H*0.70 && r.left > W*0.60){"
         "    const t = (el.innerText||el.textContent||'').trim();"
         "    const cls = (el.className||'').toString().toLowerCase();"
         "    const aria = (el.getAttribute('aria-label')||'').toLowerCase();"
         "    if(t==='投喂' || t==='喂食' || t==='喂小鸡' || t.includes('饲料') || cls.includes('feed') || cls.includes('food') || cls.includes('stock') || aria.includes('喂食') || aria.includes('饲料')){"
         "      sendTouch(el, 'touchstart', r.left+r.width/2, r.top+r.height/2);"
         "      sendTouch(el, 'touchend', r.left+r.width/2, r.top+r.height/2);"
         "      break;"
         "    }"
         "  }"
         "}"
         "}catch(e){console.error(e);}})();"];
    });
}

- (void)collectManorChickenManurePot:(NSString *)potNo {
    if (!self.enableAutoManor || !potNo.length) return;
    PSDJsBridge *bridge = (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *randNum = [AntForestManager getNumberRandom:15];
    NSString *url = (bridge == self.manorBridge && self.manorH5Url.length) ? self.manorH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
    NSString *manureArg = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.collectManurePot\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"manurePotNOs\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", potNo, timeStamp, randNum];
    [bridge _doFlushMessageQueue:manureArg url:url];
}

// 对齐 Sesame-GR AntFarmRpcCall：森林首页后台纯 RPC 庄园小课堂答题、小鸡厨房、自动召回、收爱心蛋与雇佣小鸡
static NSString *sManorQuizDoneDate = nil;
static NSString *sManorKitchenDoneDate = nil;
static NSTimeInterval sLastManorHireScanTime = 0;
static NSInteger sManorHireNeededCount = 0;
static BOOL sManorHirePending = NO;
static NSTimeInterval sManorHirePendingAt = 0;
static NSString *sManorHirePendingFriendName = nil;
static NSMutableSet<NSString *> *sManorHireTargetUserIds = nil;
static NSMutableSet<NSString *> *sManorAlreadyHiredUserIds = nil;
static NSMutableArray<NSString *> *sManorHireCandidateQueue = nil;
static NSUInteger sManorHireProbeToken = 0;

- (PSDJsBridge *)effectiveManorBridge {
    return (self.manorBridge && self.manorBridge != self.jsBridge) ? self.manorBridge : self.jsBridge;
}

- (NSString *)effectiveManorUrlForBridge:(PSDJsBridge *)bridge {
    if (bridge == self.manorBridge && self.manorH5Url.length) return self.manorH5Url;
    return [self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
}

- (void)runManorDailyQuizBackground {
    if (!self.enableAutoManor || !isWithinTaskActiveHours()) return;
    NSString *today = getCurrentDateString();
    if ([sManorQuizDoneDate isEqualToString:today]) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    static NSTimeInterval sLastQuizReq = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastQuizReq < 60.0) return;
    sLastQuizReq = now;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *argQuiz = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.reading.game.dadaDaily.home\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"activityId\":100,\"dadaVersion\":\"1.3.0\",\"version\":1}],\"getResponse\":true},\"callbackId\":\"rpc_manor_quiz_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argQuiz url:[self effectiveManorUrlForBridge:bridge]];
}

- (void)runManorKitchenBackground {
    if (!self.enableAutoManor || !isWithinTaskActiveHours()) return;
    NSString *today = getCurrentDateString();
    if ([sManorKitchenDoneDate isEqualToString:today]) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    sManorKitchenDoneDate = today;
    NSString *url = [self effectiveManorUrlForBridge:bridge];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *uid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *argDaily = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.collectDailyFoodMaterial\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"collectDailyFoodMaterialAmount\":1,\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"antfarmzuofanrw\",\"version\":\"unknown\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_kitchen_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argDaily url:url];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *ts2 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
        NSString *argLimited = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.collectDailyLimitedFoodMaterial\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"collectDailyLimitedFoodMaterialAmount\":1,\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"kitchen\",\"version\":\"unknown\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_kitchen_%@.%@\"}]", ts2, [AntForestManager getNumberRandom:12]];
        [self safeFlushBridge:bridge message:argLimited url:url];
    });
    if (uid.length) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *ts3 = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
            NSString *argCook = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.cook\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"antfarmzuofanrw\",\"userId\":\"%@\",\"version\":\"unknown\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_cook_%@.%@\"}]", uid, ts3, [AntForestManager getNumberRandom:12]];
            [self safeFlushBridge:bridge message:argCook url:url];
        });
    }
}

- (void)harvestManorEggsWithFarmId:(NSString *)farmId {
    if (!self.enableAutoManor || !farmId.length) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    static NSTimeInterval sLastHarvestTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastHarvestTime < 30.0) return;
    sLastHarvestTime = now;
    [self recordStage:@"蚂蚁庄园：检测到爱心鸡蛋已成熟，正在后台自动收取..."];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *argHarvest = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.harvestProduce\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"canMock\":true,\"farmId\":\"%@\",\"giftType\":\"\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_egg_%@.%@\"}]", farmId, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argHarvest url:[self effectiveManorUrlForBridge:bridge]];
}

- (void)recallManorChickenWithAnimalId:(NSString *)animalId currentFarmId:(NSString *)currentFarmId masterFarmId:(NSString *)masterFarmId locationType:(NSString *)locationType masterUserId:(NSString *)masterUserId {
    if (!self.enableAutoManor || !animalId.length) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    static NSTimeInterval sLastRecallTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLastRecallTime < 30.0) return;
    sLastRecallTime = now;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *url = [self effectiveManorUrlForBridge:bridge];
    if ([locationType isEqualToString:@"ORCHARD"] && masterUserId.length) {
        [self recordStage:@"蚂蚁庄园：检测到小鸡被拉去芭芭农场除草，正在后台自动召回..."];
        NSString *argRecall = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antorchard.recallAnimal\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalId\":\"%@\",\"orchardUserId\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"zhuangyuan_zhaohuixiaoji\",\"version\":\"0.1.2403061630.6\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_recall_%@.%@\"}]", animalId, masterUserId, ts, [AntForestManager getNumberRandom:12]];
        [self safeFlushBridge:bridge message:argRecall url:url];
    } else if (currentFarmId.length && masterFarmId.length) {
        [self recordStage:@"蚂蚁庄园：检测到小鸡外出不在家，正在后台自动召回..."];
        NSString *argRecall = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.recallAnimal\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalId\":\"%@\",\"currentFarmId\":\"%@\",\"masterFarmId\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_recall_%@.%@\"}]", animalId, currentFarmId, masterFarmId, ts, [AntForestManager getNumberRandom:12]];
        [self safeFlushBridge:bridge message:argRecall url:url];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self enterManorFarm];
    });
}

- (void)startManorHireChickenScanWithNeededCount:(NSInteger)neededCount {
    if (!self.enableAutoManor || isEnergyPriorityQuietWindow() || neededCount <= 0) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (sManorHirePending && (now - sManorHirePendingAt > 20.0)) {
        sManorHirePending = NO;
    }
    if (sManorHirePending) return;
    if (now - sLastManorHireScanTime < 90.0) return;
    sLastManorHireScanTime = now;
    sManorHireNeededCount = neededCount;
    if (!sManorHireTargetUserIds) sManorHireTargetUserIds = [NSMutableSet set];
    [sManorHireTargetUserIds removeAllObjects];
    if (!sManorHireCandidateQueue) sManorHireCandidateQueue = [NSMutableArray array];
    [sManorHireCandidateQueue removeAllObjects];
    
    // 若用户已在设置中手动指定雇佣好友名单，严格仅从指定名单中探测并雇佣（跳过自己和已在打工的好友）
    NSArray<NSString *> *selectedFriends = self.manorHireFriendIds;
    if (selectedFriends.count > 0) {
        for (NSString *uid in selectedFriends) {
            if (!uid.length || [uid isEqualToString:self.myUserId]) continue;
            if (sManorAlreadyHiredUserIds && [sManorAlreadyHiredUserIds containsObject:uid]) continue;
            if (![sManorHireCandidateQueue containsObject:uid]) {
                [sManorHireCandidateQueue addObject:uid];
            }
        }
        if (sManorHireCandidateQueue.count > 0) {
            [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：当前可雇佣 %ld 只小鸡，按指定名单依次探测 %lu 位好友...", (long)neededCount, (unsigned long)sManorHireCandidateQueue.count]];
            [self probeNextManorHireCandidate];
        } else {
            sManorHireNeededCount = 0;
            [self recordStage:@"蚂蚁庄园：指定雇佣名单中的好友小鸡均已在打工中，暂无需重复雇佣"];
        }
        return;
    }
    
    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：当前可雇佣 %ld 只好友小鸡，正在查找可雇佣好友...", (long)neededCount]];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
    NSString *argRank = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.rankingList\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"pageSize\":20,\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"startNum\":0,\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_hire_rank_%@.%@\"}]", ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argRank url:[self effectiveManorUrlForBridge:bridge]];
}

- (void)probeNextManorHireCandidate {
    if (!self.enableAutoManor || sManorHireNeededCount <= 0 || !sManorHireCandidateQueue.count) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSString *uid = [sManorHireCandidateQueue firstObject];
    [sManorHireCandidateQueue removeObjectAtIndex:0];
    if (!uid.length) return;
    if (!sManorHireTargetUserIds) sManorHireTargetUserIds = [NSMutableSet set];
    [sManorHireTargetUserIds addObject:uid];
    NSUInteger token = ++sManorHireProbeToken;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *argEnterFriend = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.enterFarm\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"queryLastRecordNum\":true,\"recall\":false,\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"userId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_hire_enter_%@.%@\"}]", uid, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argEnterFriend url:[self effectiveManorUrlForBridge:bridge]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token == sManorHireProbeToken && sManorHireNeededCount > 0 && !sManorHirePending && sManorHireCandidateQueue.count > 0) {
            [sManorHireTargetUserIds removeObject:uid];
            [self probeNextManorHireCandidate];
        }
    });
}

- (void)collectManorChickenManure {
    if (!self.enableAutoManor) return;
    
    NSString *today = getCurrentDateString();
    if ([self.lastManorManureCollectDate isEqualToString:today]) {
        return;
    }
    
    static NSTimeInterval lastCollectTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastCollectTime < 15) return;
    lastCollectTime = now;
    
    [self executeManorScriptOnWebView:@"(()=>{try{"
     "function triggerClick(el){if(!el)return;try{el.click();}catch(e){}}"
     "const all=Array.from(document.querySelectorAll('*'));"
     "for(const el of all){"
     "  const t=(el.innerText||el.getAttribute('aria-label')||'').trim();"
     "  if(t.includes('肥料')||t.includes('收肥料')||t.includes('金色肥料')||el.className?.includes?.('manure')){"
     "    triggerClick(el);"
     "    console.log('[AntForestPort] Clicked chicken manure pile');break;"
     "  }"
     "}"
     "}catch(e){}})();"];
}

- (void)runManorBackgroundMonitor {
    if (!self.enableAutoManor || isEnergyPriorityQuietWindow()) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    static NSTimeInterval sLastManorMonitorTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval minGap = MAX(45.0, MIN(240.0, self.collectInterval * 0.5));
    if (now - sLastManorMonitorTime < minGap) return;
    sLastManorMonitorTime = now;
    
    // 1. 每次后台循环必查庄园主页状态：持续监控饭盆余粮喂食、小鸡外出召回、偷吃小鸡驱赶、被召回的雇佣小鸡补雇、爱心蛋与肥料收取
    [self enterManorFarm];
    
    // 2. 活跃时段内同步体检签到、小课堂答题、小鸡厨房与庄园饲料任务（有背包空位时立即补领饲料）
    if (isWithinTaskActiveHours()) {
        [self signManorDaily];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self runManorDailyQuizBackground];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self runManorKitchenBackground];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self queryManorFarmTasks];
        });
    }
}

static BOOL sManorDrawRunning = NO;
static NSTimeInterval sManorDrawStartedAt = 0;
static NSUInteger sManorDrawRunToken = 0;
static NSInteger sManorDrawDailyPass = 0;
static NSInteger sManorDrawIpPass = 0;
static NSTimeInterval sLastManorDrawMachineRunAt = 0;
static NSTimeInterval sLastManorDrawListSentAt = 0;
static NSString *sManorDrawListPendingScene = nil;
static NSString *sManorDrawActPendingScene = nil;
static NSTimeInterval sLastManorDrawDailyPlayAt = 0;
static NSTimeInterval sLastManorDrawIpPlayAt = 0;
static NSTimeInterval sLastManorDrawIpTriggerAt = 0;
static NSString *sManorDrawAttemptDate = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sManorDrawAttemptCounts = nil;

static BOOL isSafeManorDrawTask(NSString *bizKey, NSString *title, NSString *desc) {
    NSString *lt = title ? title.lowercaseString : @"";
    NSString *ld = desc ? desc.lowercaseString : @"";
    NSString *lb = bizKey ? bizKey.lowercaseString : @"";
    NSString *all = [NSString stringWithFormat:@"%@|%@|%@", lt, ld, lb];
    NSArray *blocked = @[
        @"捐款", @"捐赠", @"筹款", @"juankuan", @"choukuan", @"heart_donat",
        @"支付", @"付款", @"购买", @"下单", @"充值", @"缴费", @"月卡", @"还款", @"退税", @"发票",
        @"pay", @"charge", @"xiadan", @"zhifu", @"goumai", @"chongzhi", @"jiaofei",
        @"借呗", @"花呗", @"信用卡", @"理财", @"基金", @"保险", @"好医保", @"开户", @"办卡",
        @"回收", @"外卖", @"打车", @"出行", @"寄件", @"购票", @"火车票", @"机票", @"酒店", @"点单",
        @"快手", @"美团", @"今日头条", @"抖音", @"淘宝闪购", @"闲鱼", @"高德",
        @"订单", @"闯关", @"通过1关", @"邀请", @"助力", @"好友一起", @"小鸡厨房", @"雇佣", @"喂食"
    ];
    for (NSString *kw in blocked) {
        if ([all containsString:kw]) return NO;
    }
    return YES;
}

- (void)queryManorDrawTaskListForScene:(NSString *)taskSceneCode {
    if (!self.enableAutoManor || !taskSceneCode.length || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    BOOL isIP = [taskSceneCode containsString:@"IP"];
    sManorDrawListPendingScene = [taskSceneCode copy];
    sLastManorDrawListSentAt = [[NSDate date] timeIntervalSince1970];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)(sLastManorDrawListSentAt * 1000)];
    NSString *tag = isIP ? @"ip" : @"daily";
    NSString *argList = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.listFarmTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"signSceneCode\":\"\",\"source\":\"H5\",\"taskSceneCode\":\"%@\",\"topTask\":\"\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_list_%@_%@.%@\"}]", taskSceneCode, tag, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argList url:[self effectiveManorUrlForBridge:bridge]];
}

- (void)queryManorDrawMachineActivityForScene:(NSString *)scene otherScene:(NSString *)otherScene {
    if (!self.enableAutoManor || !scene.length || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    BOOL isIP = [scene containsString:@"ip"];
    sManorDrawActPendingScene = [scene copy];
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *tag = isIP ? @"ip" : @"daily";
    NSString *argAct = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.queryDrawMachineActivity\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"otherScenes\":[\"%@\"],\"requestType\":\"RPC\",\"scene\":\"%@\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_act_%@_%@.%@\"}]", otherScene ?: @"", scene, tag, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argAct url:[self effectiveManorUrlForBridge:bridge]];
}

- (void)receiveManorDrawTaskAward:(NSString *)taskId awardType:(NSString *)awardType taskSceneCode:(NSString *)taskSceneCode title:(NSString *)title {
    if (!self.enableAutoManor || !taskId.length || !taskSceneCode.length) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
    NSString *argAward = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.receiveFarmTaskAward\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"awardType\":\"%@\",\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"taskId\":\"%@\",\"taskSceneCode\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_award_%@.%@\"}]", awardType ?: @"", taskId, taskSceneCode, ts, [AntForestManager getNumberRandom:12]];
    [self safeFlushBridge:bridge message:argAward url:[self effectiveManorUrlForBridge:bridge]];
    if (title.length) {
        [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：领取装扮抽抽乐“%@”抽奖次数", title]];
    }
}

- (void)runManorDrawMachineBackground {
    if (!self.enableAutoManor || !isWithinTaskActiveHours()) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (sManorDrawRunning && (now - sManorDrawStartedAt < 85.0)) return;
    if (now - sLastManorDrawMachineRunAt < 900.0) return;
    sLastManorDrawMachineRunAt = now;
    sManorDrawRunning = YES;
    sManorDrawStartedAt = now;
    sManorDrawDailyPass = 0;
    sManorDrawIpPass = 0;
    NSUInteger myToken = ++sManorDrawRunToken;
    
    NSString *uid = self.myUserId.length ? self.myUserId : ([[NSUserDefaults standardUserDefaults] stringForKey:@"lastKnownUserId"] ?: @"");
    NSString *url = [self effectiveManorUrlForBridge:bridge];
    if (uid.length) {
        NSString *ts = [NSString stringWithFormat:@"%ld", (long)(now * 1000)];
        NSString *argCabin = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.queryLoveCabin\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"LOVECABIN\",\"userId\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_cabin_%@.%@\"}]", uid, ts, [AntForestManager getNumberRandom:12]];
        [self safeFlushBridge:bridge message:argCabin url:url];
    }
    // 严格串行第 1 阶段：先跑完日常装扮抽抽乐池（含做完后刷新出的新任务复刷），全部结束后才进入 IP 装扮抽抽乐池
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self queryManorDrawTaskListForScene:@"ANTFARM_DAILY_DRAW_TASK"];
    });
    // 安全看门狗：最多 80 秒强制释放装扮抽抽乐串行锁，防止网络丢包阻塞后续模块
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(80.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sManorDrawRunning && sManorDrawRunToken == myToken) {
            sManorDrawRunning = NO;
        }
    });
}

- (void)handleManorDrawTaskList:(NSArray *)taskList taskSceneCode:(NSString *)taskSceneCode {
    if (!self.enableAutoManor || !taskList.count || !taskSceneCode.length) return;
    PSDJsBridge *bridge = [self effectiveManorBridge];
    if (!bridge) return;
    NSString *url = [self effectiveManorUrlForBridge:bridge];
    BOOL isIP = [taskSceneCode containsString:@"IP"];
    NSString *poolName = isIP ? @"IP装扮抽抽乐" : @"日常装扮抽抽乐";
    NSString *doSource = isIP ? @"ip_ccl" : @"antfarm_villa";
    NSString *actScene = isIP ? @"ipDrawMachine" : @"dailyDrawMachine";
    NSString *otherScene = isIP ? @"dailyDrawMachine" : @"ipDrawMachine";
    
    NSString *today = getCurrentDateString();
    @synchronized(self) {
        if (![sManorDrawAttemptDate isEqualToString:today]) {
            sManorDrawAttemptDate = [today copy];
            sManorDrawAttemptCounts = [NSMutableDictionary dictionary];
        }
    }
    
    NSInteger claimedCount = 0;
    NSInteger todoScheduled = 0;
    double cursorDelay = 0.0;
    const NSInteger kMaxDrawTodoPerBatch = 10;
    
    for (id obj in taskList) {
        if (![obj isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *task = (NSDictionary *)obj;
        NSString *status = [NSString stringWithFormat:@"%@", task[@"taskStatus"] ?: @""];
        if ([status isEqualToString:@"RECEIVED"] || [status isEqualToString:@"COMPLETED"]) continue;
        
        NSString *taskId = [NSString stringWithFormat:@"%@", task[@"taskId"] ?: @""];
        NSString *bizKey = [NSString stringWithFormat:@"%@", task[@"bizKey"] ?: taskId];
        NSString *title = [NSString stringWithFormat:@"%@", task[@"title"] ?: (bizKey.length ? bizKey : @"抽抽乐任务")];
        NSString *desc = [NSString stringWithFormat:@"%@", task[@"desc"] ?: @""];
        NSString *awardType = [NSString stringWithFormat:@"%@", task[@"awardType"] ?: @""];
        NSInteger rightsTimes = [task[@"rightsTimes"] integerValue];
        NSInteger rightsTimesLimit = [task[@"rightsTimesLimit"] integerValue];
        NSString *jumpUrl = [NSString stringWithFormat:@"%@", task[@"targetUrl"] ?: (task[@"taskJumpUrl"] ?: (task[@"link"] ?: @""))];
        
        // 第 1 步：已完成待领奖的优先领奖
        if ([status isEqualToString:@"FINISHED"] || [status isEqualToString:@"TO_RECEIVE"] || [status isEqualToString:@"CAN_RECEIVE"]) {
            claimedCount++;
            cursorDelay += 0.7;
            double cDelay = cursorDelay;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self receiveManorDrawTaskAward:taskId awardType:awardType taskSceneCode:taskSceneCode title:title];
            });
            if (rightsTimesLimit <= 0 || rightsTimes >= rightsTimesLimit) {
                continue;
            }
        }
        
        if (![status isEqualToString:@"TODO"] && !(rightsTimesLimit > 0 && rightsTimes < rightsTimesLimit)) continue;
        if (!isSafeManorDrawTask(bizKey, title, desc)) continue;
        if (todoScheduled >= kMaxDrawTodoPerBatch) continue;
        
        NSInteger remainRounds = (rightsTimesLimit > 1) ? MAX(1, MIN(rightsTimesLimit - rightsTimes, 5)) : 1;
        NSString *attemptKey = [NSString stringWithFormat:@"%@:%@", taskSceneCode, taskId.length ? taskId : bizKey];
        NSInteger allowedRounds = 0;
        @synchronized(self) {
            NSInteger used = [sManorDrawAttemptCounts[attemptKey] integerValue];
            NSInteger maxAttempts = (rightsTimesLimit > 1) ? MIN(rightsTimesLimit + 1, 6) : 2;
            if (used >= maxAttempts) continue;
            allowedRounds = MIN(remainRounds, maxAttempts - used);
            sManorDrawAttemptCounts[attemptKey] = @(used + allowedRounds);
        }
        if (allowedRounds <= 0) continue;
        
        todoScheduled++;
        BOOL useFinishTask = ([taskId containsString:@"SHANGYEHUA"] || ([title containsString:@"玩"] && [desc containsString:@"玩"] && [desc containsString:@"s"]));
        for (NSInteger roundIdx = 0; roundIdx < allowedRounds; roundIdx++) {
            cursorDelay += (roundIdx == 0 ? 1.8 : 3.4);
            double roundDelay = cursorDelay;
            NSString *progressSuffix = (rightsTimesLimit > 1) ? [NSString stringWithFormat:@" (%ld/%ld)", (long)(rightsTimes + roundIdx + 1), (long)rightsTimesLimit] : @"";
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(roundDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                if (jumpUrl.length && roundIdx == 0) {
                    [self submitMiniGameEnterEventsForJumpUrl:jumpUrl sceneCode:taskSceneCode bridge:bridge];
                }
                if (useFinishTask && taskId.length) {
                    NSString *outBizNo = [NSString stringWithFormat:@"%@_%@_%@", taskId, ts, [AntForestManager getNumberRandom:8]];
                    NSString *argFinish = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antiep.finishTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"outBizNo\":\"%@\",\"requestType\":\"RPC\",\"sceneCode\":\"%@\",\"source\":\"ADBASICLIB\",\"taskType\":\"%@\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_fin_%@.%@\"}]", outBizNo, taskSceneCode, taskId, ts, [AntForestManager getNumberRandom:10]];
                    [self safeFlushBridge:bridge message:argFinish url:url];
                } else if (bizKey.length) {
                    NSString *argDo = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.doFarmTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizKey\":\"%@\",\"requestType\":\"RPC\",\"sceneCode\":\"ANTFARM\",\"source\":\"%@\",\"taskSceneCode\":\"%@\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_draw_do_%@.%@\"}]", bizKey, doSource, taskSceneCode, ts, [AntForestManager getNumberRandom:10]];
                    [self safeFlushBridge:bridge message:argDo url:url];
                }
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：正在完成%@任务“%@”%@", poolName, title, progressSuffix]];
                if (taskId.length) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self receiveManorDrawTaskAward:taskId awardType:awardType taskSceneCode:taskSceneCode title:[NSString stringWithFormat:@"%@%@", title, progressSuffix]];
                    });
                }
            });
        }
    }
    
    // 严格串行推进：
    // 1. 若本轮有实际做任务或领奖且复刷轮次 < 2（最多连续 3 轮），自动再次拉取本池列表以捕捉做完旧任务后新解锁的新任务；
    // 2. 若本池已全部做完或达到复刷上限，则查本池最终累计次数（日常池结束后由此衔接启动 IP 池，IP 池结束后释放串行锁）
    NSInteger currentPass = isIP ? sManorDrawIpPass : sManorDrawDailyPass;
    if ((claimedCount > 0 || todoScheduled > 0) && currentPass < 2) {
        if (isIP) sManorDrawIpPass++;
        else sManorDrawDailyPass++;
        double recheckDelay = cursorDelay + 2.8;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(recheckDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self queryManorDrawTaskListForScene:taskSceneCode];
        });
    } else {
        double finishDelay = (claimedCount > 0 || todoScheduled > 0) ? (cursorDelay + 2.6) : 0.6;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(finishDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self queryManorDrawMachineActivityForScene:actScene otherScene:otherScene];
        });
    }
}

- (void)checkAndRunManorAutomations {
    if (!self.enableAutoManor) return;
    
    static NSTimeInterval lastCheckTime = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastCheckTime < 15.0) return;
    lastCheckTime = now;
    
    self.isManorChickenEating = NO;
    
    [self recordStage:@"蚂蚁庄园：正在执行日常自动化体检..."];
    
    // 0. 主动刷新庄园主页状态（获取小鸡进食、饭盆余粮、饲料存量等状态）
    [self enterManorFarm];
    
    // 1. 每日签到
    [self signManorDaily];
    
    // 2. 智能答题（森林首页走纯 RPC dadaDaily，进入庄园页同时兼容前端脚本）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self runManorDailyQuizBackground];
        [self answerManorClassroomQuestion];
    });
    
    // 2.5 小鸡厨房领每日免费食材并自动做菜
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self runManorKitchenBackground];
    });
    
    // 3. 收取肥料（仅在今日未收取时尝试）
    NSString *today = getCurrentDateString();
    if (![self.lastManorManureCollectDate isEqualToString:today]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self collectManorChickenManure];
        });
    }
    
    // 4. 投喂/召回/驱赶/雇佣统一交由 enterManorFarm 回包按“驱赶 → 召回 → 喂食 → 雇佣”严格顺序触发，不再盲目提前投喂
    // 5. 庄园饲料任务体检与做任务（装扮抽抽乐由主串行链作为紧随其后的独立串行步骤执行，杜绝交错）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self queryManorFarmTasks];
    });
}

- (void)handleManorResponse:(NSDictionary *)dict {
    if (!self.enableAutoManor) return;
    if (![dict isKindOfClass:NSDictionary.class]) return;
    
    @try {
        NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : dict;
        NSString *manorRespId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
        
        // 0.05 装扮抽抽乐单次抽奖回包 (com.alipay.antfarm.drawMachine)
        NSDictionary *drawPrize = [resData[@"drawMachinePrize"] isKindOfClass:NSDictionary.class] ? resData[@"drawMachinePrize"] : nil;
        if (drawPrize || [manorRespId containsString:@"rpc_manor_draw_play_"]) {
            NSString *prizeTitle = [NSString stringWithFormat:@"%@", drawPrize[@"title"] ?: (resData[@"title"] ?: @"")];
            if (prizeTitle.length) {
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：装扮抽抽乐抽中【%@】", prizeTitle]];
            }
            return;
        }
        
        // 0.06 装扮抽抽乐活动查询回包 (com.alipay.antfarm.queryDrawMachineActivity)
        if (resData[@"drawMachineActivity"] != nil || resData[@"otherDrawMachineActivityIds"] != nil || [manorRespId containsString:@"rpc_manor_draw_act_"] || (resData[@"drawTimes"] != nil && !resData[@"subFarmVO"] && !resData[@"farmVO"] && !resData[@"farmTaskList"])) {
            NSDictionary *actDict = [resData[@"drawMachineActivity"] isKindOfClass:NSDictionary.class] ? resData[@"drawMachineActivity"] : nil;
            NSString *actId = [NSString stringWithFormat:@"%@", actDict[@"activityId"] ?: @""];
            NSString *scene = nil;
            if ([manorRespId containsString:@"_ip_"] || [actId.lowercaseString containsString:@"ip"]) {
                scene = @"ipDrawMachine";
            } else if ([manorRespId containsString:@"_daily_"] || [actId.lowercaseString containsString:@"daily"]) {
                scene = @"dailyDrawMachine";
            } else {
                scene = sManorDrawActPendingScene.length ? sManorDrawActPendingScene : @"dailyDrawMachine";
            }
            BOOL isIP = [scene isEqualToString:@"ipDrawMachine"];
            
            NSInteger drawTimes = [resData[@"drawTimes"] integerValue];
            NSTimeInterval nowAct = [[NSDate date] timeIntervalSince1970];
            NSTimeInterval lastPlayAt = isIP ? sLastManorDrawIpPlayAt : sLastManorDrawDailyPlayAt;
            if (drawTimes > 0 && (nowAct - lastPlayAt > 600.0)) {
                if (isIP) sLastManorDrawIpPlayAt = nowAct;
                else sLastManorDrawDailyPlayAt = nowAct;
                NSString *poolLabel = isIP ? @"IP装扮抽抽乐" : @"日常装扮抽抽乐";
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：%@任务已完成，当前累计 %ld 次抽奖机会（已保留，请按需手动抽奖）", poolLabel, (long)drawTimes]];
            }
            
            // 严格池间串行：日常池彻底结束并汇总后，若存在 IP 限定抽抽乐活动才启动 IP 池；IP 池结束后立即释放串行锁
            NSArray *otherIds = [resData[@"otherDrawMachineActivityIds"] isKindOfClass:NSArray.class] ? resData[@"otherDrawMachineActivityIds"] : nil;
            if (!isIP && otherIds.count > 0 && (nowAct - sLastManorDrawIpTriggerAt > 600.0)) {
                sLastManorDrawIpTriggerAt = nowAct;
                sManorDrawIpPass = 0;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self queryManorDrawTaskListForScene:@"ANTFARM_IP_DRAW_TASK"];
                });
            } else {
                sManorDrawRunning = NO;
            }
            return;
        }
        
        // 0.1 庄园小课堂纯 RPC 答题回包 (com.alipay.reading.game.dadaDaily.home)
        NSDictionary *manorQuestion = [resData[@"question"] isKindOfClass:NSDictionary.class] ? resData[@"question"] : nil;
        if (manorQuestion && [manorQuestion[@"label"] isKindOfClass:NSArray.class]) {
            NSArray *labels = manorQuestion[@"label"];
            long long qid = [manorQuestion[@"questionId"] longLongValue];
            NSString *answer = (labels.count && [labels.firstObject isKindOfClass:NSString.class]) ? labels.firstObject : @"";
            NSString *today = getCurrentDateString();
            if (qid > 0 && answer.length && ![sManorQuizDoneDate isEqualToString:today]) {
                sManorQuizDoneDate = today;
                PSDJsBridge *bridge = [self effectiveManorBridge];
                if (bridge) {
                    [self recordStage:@"蚂蚁庄园：检测到今日小课堂问答，正在后台自动答题..."];
                    NSDictionary *reqObj = @{
                        @"activityId": @"100",
                        @"answer": answer,
                        @"dadaVersion": @"1.3.0",
                        @"questionId": @(qid),
                        @"version": @1
                    };
                    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSDictionary *payload = @{
                        @"handlerName": @"rpc",
                        @"data": @{
                            @"operationType": @"com.alipay.reading.game.dadaDaily.submit",
                            @"showError": @NO,
                            @"showLoading": @NO,
                            @"requestData": @[reqObj],
                            @"getResponse": @YES
                        },
                        @"callbackId": [NSString stringWithFormat:@"rpc_manor_quiz_sub_%@.%@", ts, [AntForestManager getNumberRandom:12]]
                    };
                    NSData *jd = [NSJSONSerialization dataWithJSONObject:@[payload] options:0 error:nil];
                    if (jd) {
                        NSString *argSub = [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding];
                        [self safeFlushBridge:bridge message:argSub url:[self effectiveManorUrlForBridge:bridge]];
                        [self recordStage:@"蚂蚁庄园：今日庄园小课堂后台答题已提交"];
                    }
                }
            }
            return;
        }
        
        // 0.2 庄园好友排行榜回包 (com.alipay.antfarm.rankingList) -> 收集全部 can_hire_action 好友排队逐个雇佣（失败自动顺延下一位）
        NSArray *manorRanking = [resData[@"rankingList"] isKindOfClass:NSArray.class] ? resData[@"rankingList"] : nil;
        if (manorRanking.count && resData[@"hasNext"] != nil && sManorHireNeededCount > 0) {
            if (!sManorHireCandidateQueue) sManorHireCandidateQueue = [NSMutableArray array];
            [sManorHireCandidateQueue removeAllObjects];
            for (id item in manorRanking) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *uid = [NSString stringWithFormat:@"%@", item[@"userId"] ?: @""];
                if (!uid.length || [uid isEqualToString:self.myUserId]) continue;
                NSArray *actions = [item[@"actionTypeList"] isKindOfClass:NSArray.class] ? item[@"actionTypeList"] : nil;
                BOOL canHire = NO;
                for (id act in actions) {
                    if ([[NSString stringWithFormat:@"%@", act] containsString:@"can_hire_action"]) {
                        canHire = YES;
                        break;
                    }
                }
                if (canHire && ![sManorHireCandidateQueue containsObject:uid]) {
                    [sManorHireCandidateQueue addObject:uid];
                }
            }
            if (sManorHireCandidateQueue.count > 0) {
                [self probeNextManorHireCandidate];
            } else {
                sManorHireNeededCount = 0;
                [self recordStage:@"蚂蚁庄园：当前好友列表中暂无可雇佣的小鸡"];
            }
            return;
        }
        
        // 0.3 雇佣小鸡回包 (com.alipay.antfarm.hireAnimal)
        if (resData[@"reduceFoodNum"] != nil || resData[@"hireAnimalId"] != nil || (sManorHirePending && resData[@"memo"] != nil && !resData[@"subFarmVO"] && !resData[@"farmVO"] && !resData[@"rankingList"])) {
            sManorHirePending = NO;
            NSString *memoStr = [NSString stringWithFormat:@"%@", resData[@"memo"] ?: @""];
            BOOL ok = [resData[@"success"] boolValue] || [memoStr isEqualToString:@"SUCCESS"] || [resData[@"reduceFoodNum"] integerValue] > 0;
            if (ok) {
                if (sManorHireNeededCount > 0) sManorHireNeededCount--;
                NSInteger cost = [resData[@"reduceFoodNum"] integerValue];
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：成功雇佣好友“%@”的小鸡来打工（消耗 %ldg 饲料）！", sManorHirePendingFriendName ?: @"好友", (long)cost]];
            } else if (memoStr.length) {
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：雇佣好友“%@”小鸡未成功（%@），尝试下一位好友...", sManorHirePendingFriendName ?: @"好友", memoStr]];
            }
            if (sManorHireNeededCount > 0 && sManorHireCandidateQueue.count > 0) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self probeNextManorHireCandidate];
                });
            }
            return;
        }
        
        // 0.35 驱赶偷吃小鸡回包 (com.alipay.antfarm.sendBackAnimal)
        if (resData[@"hitLossFood"] != nil || (resData[@"finalFoodStorage"] != nil && !resData[@"subFarmVO"])) {
            [self recordStage:@"蚂蚁庄园：已成功驱赶偷吃小鸡"];
            return;
        }
        
        // A. 小鸡与饭盆状态检测 (farmVO.subFarmVO / subFarmVO / ownAnimal)
        NSDictionary *farmVO = [resData[@"farmVO"] isKindOfClass:NSDictionary.class] ? resData[@"farmVO"] : ([dict[@"farmVO"] isKindOfClass:NSDictionary.class] ? dict[@"farmVO"] : nil);
        NSDictionary *subFarm = [resData[@"subFarmVO"] isKindOfClass:NSDictionary.class] ? resData[@"subFarmVO"] : ([farmVO[@"subFarmVO"] isKindOfClass:NSDictionary.class] ? farmVO[@"subFarmVO"] : ([dict[@"subFarmVO"] isKindOfClass:NSDictionary.class] ? dict[@"subFarmVO"] : nil));
        NSDictionary *farmUserPro = [resData[@"farmUserPro"] isKindOfClass:NSDictionary.class] ? resData[@"farmUserPro"] : ([farmVO[@"farmUserPro"] isKindOfClass:NSDictionary.class] ? farmVO[@"farmUserPro"] : nil);
        NSDictionary *ownAnimal = [resData[@"ownAnimal"] isKindOfClass:NSDictionary.class] ? resData[@"ownAnimal"] : ([dict[@"ownAnimal"] isKindOfClass:NSDictionary.class] ? dict[@"ownAnimal"] : nil);
        
        // 0.4 若当前 subFarm 是雇佣探测拉取的好友庄园，仅提取好友 animalId 发起 hireAnimal，绝不污染本人庄园状态！
        NSString *subFarmIdStr = [NSString stringWithFormat:@"%@", subFarm[@"farmId"] ?: @""];
        NSString *probeFriendUid = [NSString stringWithFormat:@"%@", farmUserPro[@"userId"] ?: (farmVO[@"masterUserInfoVO"][@"userId"] ?: (subFarm[@"masterUserInfoVO"][@"userId"] ?: @""))];
        NSArray *probeAnimals = [subFarm[@"animals"] isKindOfClass:NSArray.class] ? subFarm[@"animals"] : nil;
        if (!probeFriendUid.length && probeAnimals.count) {
            for (id aObj in probeAnimals) {
                if (![aObj isKindOfClass:NSDictionary.class]) continue;
                NSString *mUid = [NSString stringWithFormat:@"%@", aObj[@"masterUserInfoVO"][@"userId"] ?: @""];
                if (mUid.length && ![mUid isEqualToString:self.myUserId]) {
                    probeFriendUid = mUid;
                    break;
                }
            }
        }
        BOOL isExplicitSelfUser = (probeFriendUid.length > 0 && self.myUserId.length > 0 && [probeFriendUid isEqualToString:self.myUserId]);
        BOOL isDifferentFarmFromSelf = !isExplicitSelfUser && (
            (probeFriendUid.length > 0 && self.myUserId.length > 0 && ![probeFriendUid isEqualToString:self.myUserId]) ||
            (subFarmIdStr.length > 0 && self.myUserId.length > 0 && ![subFarmIdStr containsString:self.myUserId])
        );
        BOOL isFriendHireProbe = (subFarm != nil) && (
            (probeFriendUid.length && ![probeFriendUid isEqualToString:self.myUserId] && [sManorHireTargetUserIds containsObject:probeFriendUid]) ||
            (isDifferentFarmFromSelf && sManorHireTargetUserIds.count > 0)
        );
        if (isFriendHireProbe) {
            if (probeFriendUid.length) {
                [sManorHireTargetUserIds removeObject:probeFriendUid];
            }
            NSString *targetAnimalId = nil;
            for (id aObj in probeAnimals) {
                if (![aObj isKindOfClass:NSDictionary.class]) continue;
                NSString *mUid = [NSString stringWithFormat:@"%@", aObj[@"masterUserInfoVO"][@"userId"] ?: @""];
                if (!probeFriendUid.length || [mUid isEqualToString:probeFriendUid] || ![mUid isEqualToString:self.myUserId]) {
                    NSString *aid = [NSString stringWithFormat:@"%@", aObj[@"animalId"] ?: @""];
                    if (aid.length) {
                        targetAnimalId = aid;
                        if (!probeFriendUid.length && mUid.length) probeFriendUid = mUid;
                        break;
                    }
                }
            }
            if (subFarmIdStr.length && targetAnimalId.length && sManorHireNeededCount > 0) {
                PSDJsBridge *bridge = [self effectiveManorBridge];
                if (bridge) {
                    NSString *friendName = probeFriendUid.length ? [self friendDisplayNameForUser:probeFriendUid] : @"";
                    if (!friendName.length || [friendName isEqualToString:@"好友"]) {
                        NSString *fn2 = [AntForestManager extractNameFromDictionary:farmUserPro];
                        if (fn2.length) friendName = fn2;
                    }
                    if (!friendName.length) friendName = @"好友";
                    sManorHirePending = YES;
                    sManorHirePendingAt = [[NSDate date] timeIntervalSince1970];
                    sManorHirePendingFriendName = [friendName copy];
                    sManorHireProbeToken++;
                    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：正在雇佣好友“%@”的小鸡来打工...", friendName]];
                    NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                    NSString *argHire = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.hireAnimal\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"friendFarmId\":\"%@\",\"hireActionType\":\"HIRE_IN_FRIEND_FARM\",\"hireAnimalId\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"sendCardChat\":false,\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_hire_%@.%@\"}]", subFarmIdStr, targetAnimalId, ts, [AntForestManager getNumberRandom:12]];
                    [self safeFlushBridge:bridge message:argHire url:[self effectiveManorUrlForBridge:bridge]];
                }
            } else if (sManorHireNeededCount > 0 && sManorHireCandidateQueue.count > 0) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self probeNextManorHireCandidate];
                });
            }
            return;
        }
        // 额外保护：若 subFarmId 明确属于他人庄园，绝不当作本人庄园处理
        if (isDifferentFarmFromSelf) {
            return;
        }
        
        if (subFarm || ownAnimal) {
            sLastManorSubFarmReceivedAt = [[NSDate date] timeIntervalSince1970];
            if (subFarm[@"farmId"]) {
                self.lastManorFarmId = [NSString stringWithFormat:@"%@", subFarm[@"farmId"]];
            } else if (ownAnimal[@"farmId"]) {
                self.lastManorFarmId = [NSString stringWithFormat:@"%@", ownAnimal[@"farmId"]];
            } else if (ownAnimal[@"masterFarmId"]) {
                self.lastManorFarmId = [NSString stringWithFormat:@"%@", ownAnimal[@"masterFarmId"]];
            }
            
            NSString *farmId = self.lastManorFarmId;
            NSArray *animals = [subFarm[@"animals"] isKindOfClass:NSArray.class] ? subFarm[@"animals"] : nil;
            if (animals.count > 0) {
                for (NSDictionary *animal in animals) {
                    if ([animal isKindOfClass:NSDictionary.class]) {
                        NSString *mFarmId = [NSString stringWithFormat:@"%@", animal[@"masterFarmId"] ?: @""];
                        NSString *aFarmId = [NSString stringWithFormat:@"%@", animal[@"farmId"] ?: @""];
                        if ((farmId.length && ([mFarmId isEqualToString:farmId] || [aFarmId isEqualToString:farmId])) ||
                            [animal[@"animalStatusVO"][@"animalInteractStatus"] isEqualToString:@"HOME"]) {
                            self.lastManorAnimalId = [NSString stringWithFormat:@"%@", animal[@"animalId"]];
                            break;
                        }
                    }
                }
                if (!self.lastManorAnimalId.length && animals.firstObject[@"animalId"]) {
                    self.lastManorAnimalId = [NSString stringWithFormat:@"%@", animals.firstObject[@"animalId"]];
                }
            } else if (ownAnimal[@"animalId"]) {
                self.lastManorAnimalId = [NSString stringWithFormat:@"%@", ownAnimal[@"animalId"]];
            }
            
            NSInteger foodStock = 0;
            if (subFarm[@"foodStock"]) {
                foodStock = [subFarm[@"foodStock"] integerValue];
            } else if (farmVO[@"foodStock"]) {
                foodStock = [farmVO[@"foodStock"] integerValue];
            } else if (resData[@"foodStock"]) {
                foodStock = [resData[@"foodStock"] integerValue];
            } else if (dict[@"foodStock"]) {
                foodStock = [dict[@"foodStock"] integerValue];
            }
            NSInteger foodStockLimit = [subFarm[@"foodStockLimit"] respondsToSelector:@selector(integerValue)] ? [subFarm[@"foodStockLimit"] integerValue] : ([farmVO[@"foodStockLimit"] respondsToSelector:@selector(integerValue)] ? [farmVO[@"foodStockLimit"] integerValue] : ([resData[@"foodStockLimit"] respondsToSelector:@selector(integerValue)] ? [resData[@"foodStockLimit"] integerValue] : 1800));
            if (foodStock > 0 || subFarm[@"foodStock"] != nil || farmVO[@"foodStock"] != nil) {
                self.lastManorFoodStock = foodStock;
            }
            if (foodStockLimit > 0) {
                self.lastManorFoodStockLimit = foodStockLimit;
            }
            
            NSInteger foodInTrough = 0;
            if (subFarm[@"foodInTrough"]) {
                foodInTrough = [subFarm[@"foodInTrough"] integerValue];
            }
            NSInteger foodLimit = [subFarm[@"foodInTroughLimit"] respondsToSelector:@selector(integerValue)] ? [subFarm[@"foodInTroughLimit"] integerValue] : 180;
            NSInteger countdown = [subFarm[@"countdown"] respondsToSelector:@selector(integerValue)] ? [subFarm[@"countdown"] integerValue] : 0;
            
            // 真实判定：食盆余粮满了，或者倒计时大于0且盆内有粮，才算真正进食中
            BOOL isEating = (foodInTrough >= foodLimit) || (countdown > 0 && foodInTrough > 0);
            self.isManorChickenEating = isEating;
            
            NSDictionary *manureVO = [subFarm[@"manureVO"] isKindOfClass:NSDictionary.class] ? subFarm[@"manureVO"] : nil;
            if (manureVO) {
                NSArray *potList = manureVO[@"manurePotList"];
                for (NSDictionary *pot in potList) {
                    if ([pot isKindOfClass:NSDictionary.class]) {
                        NSString *potNo = pot[@"manurePotNO"];
                        NSInteger potNum = [pot[@"manurePotNum"] integerValue];
                        if (potNo.length && potNum >= 100) {
                            [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：打扫鸡屎/肥料（罐内 %ldg），正在自动收取...", (long)potNum]];
                            [self collectManorChickenManurePot:potNo];
                        }
                    }
                }
            }
            
            // A.2 检测爱心鸡蛋成熟（benevolenceScore >= 1.0）自动收蛋
            double benevolence = 0.0;
            NSDictionary *farmProduce = [subFarm[@"farmProduce"] isKindOfClass:NSDictionary.class] ? subFarm[@"farmProduce"] : nil;
            if ([farmProduce[@"benevolenceScore"] respondsToSelector:@selector(doubleValue)]) {
                benevolence = [farmProduce[@"benevolenceScore"] doubleValue];
            } else if ([farmUserPro[@"benevolenceScore"] respondsToSelector:@selector(doubleValue)]) {
                benevolence = [farmUserPro[@"benevolenceScore"] doubleValue];
            } else if ([subFarm[@"benevolenceScore"] respondsToSelector:@selector(doubleValue)]) {
                benevolence = [subFarm[@"benevolenceScore"] doubleValue];
            }
            if (benevolence >= 1.0 && farmId.length) {
                [self harvestManorEggsWithFarmId:farmId];
            }
            
            // 严格对齐 Sesame-GR 串行动作顺序：1) 驱赶偷吃小鸡 → 2) 召回自家外出小鸡（不在家绝不喂食！）→ 3) 回家且空盆再喂食 → 4) 确认进食后再雇佣好友小鸡
            // Step 1: 检测并驱赶偷吃的好友小鸡 (STEALING 且非 GUEST/WORK)，同时记录当前已在打工的雇佣好友 ID
            NSInteger validChickenCount = 0;
            BOOL didKickThief = NO;
            if (!sManorAlreadyHiredUserIds) sManorAlreadyHiredUserIds = [NSMutableSet set];
            [sManorAlreadyHiredUserIds removeAllObjects];
            if (animals.count > 0) {
                PSDJsBridge *kickBridge = [self effectiveManorBridge];
                NSString *kickUrl = kickBridge ? [self effectiveManorUrlForBridge:kickBridge] : nil;
                for (NSDictionary *a in animals) {
                    if (![a isKindOfClass:NSDictionary.class]) continue;
                    NSString *mFid = [NSString stringWithFormat:@"%@", a[@"masterFarmId"] ?: @""];
                    NSString *mUid = [NSString stringWithFormat:@"%@", a[@"masterUserInfoVO"][@"userId"] ?: (a[@"masterUserId"] ?: @"")];
                    NSString *iStatus = [NSString stringWithFormat:@"%@", a[@"animalStatusVO"][@"animalInteractStatus"] ?: (a[@"animalInteractStatus"] ?: @"")];
                    NSString *subType = [NSString stringWithFormat:@"%@", a[@"subAnimalType"] ?: @""];
                    BOOL isThief = [iStatus isEqualToString:@"STEALING"] &&
                                   ![subType isEqualToString:@"GUEST"] &&
                                   ![subType isEqualToString:@"WORK"] &&
                                   (farmId.length == 0 || ![mFid isEqualToString:farmId]);
                    if (isThief) {
                        NSString *thiefAid = [NSString stringWithFormat:@"%@", a[@"animalId"] ?: @""];
                        NSString *curFid = [NSString stringWithFormat:@"%@", a[@"currentFarmId"] ?: (farmId ?: @"")];
                        if (thiefAid.length && curFid.length && mFid.length && kickBridge) {
                            didKickThief = YES;
                            [self recordStage:@"蚂蚁庄园：发现偷吃小鸡，正在后台自动驱赶..."];
                            NSString *tsK = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                            NSString *argKick = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.sendBackAnimal\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"animalId\":\"%@\",\"currentFarmId\":\"%@\",\"masterFarmId\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"sendType\":\"NORMAL\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_manor_kick_%@.%@\"}]", thiefAid, curFid, mFid, tsK, [AntForestManager getNumberRandom:12]];
                            [self safeFlushBridge:kickBridge message:argKick url:kickUrl];
                        }
                    } else {
                        validChickenCount++;
                        if (mUid.length && ![mUid isEqualToString:self.myUserId]) {
                            [sManorAlreadyHiredUserIds addObject:mUid];
                        }
                    }
                }
            }
            
            // Step 2: 检测自家小鸡是否外出不在家；若不在家则先召回并等待回家后再喂食/雇佣（绝不同毫秒并发喂食！）
            NSDictionary *checkAnimal = ownAnimal;
            if (!checkAnimal && animals.count) {
                for (NSDictionary *a in animals) {
                    if ([a isKindOfClass:NSDictionary.class]) {
                        NSString *mFid = [NSString stringWithFormat:@"%@", a[@"masterFarmId"] ?: @""];
                        if (farmId.length && [mFid isEqualToString:farmId]) {
                            checkAnimal = a;
                            break;
                        }
                    }
                }
            }
            BOOL isOwnChickenAway = NO;
            if (checkAnimal) {
                NSString *interactStatus = [NSString stringWithFormat:@"%@", checkAnimal[@"animalStatusVO"][@"animalInteractStatus"] ?: (checkAnimal[@"animalInteractStatus"] ?: @"HOME")];
                if (interactStatus.length && ![interactStatus isEqualToString:@"HOME"]) {
                    isOwnChickenAway = YES;
                    NSString *aid = [NSString stringWithFormat:@"%@", checkAnimal[@"animalId"] ?: (self.lastManorAnimalId ?: @"")];
                    NSString *curFid = [NSString stringWithFormat:@"%@", checkAnimal[@"currentFarmId"] ?: @""];
                    NSString *locType = [NSString stringWithFormat:@"%@", checkAnimal[@"locationType"] ?: @""];
                    NSString *masterUid = [NSString stringWithFormat:@"%@", checkAnimal[@"currentFarmMasterUserId"] ?: @""];
                    double recallDelay = didKickThief ? 1.5 : 0.2;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(recallDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self recallManorChickenWithAnimalId:aid currentFarmId:curFid masterFarmId:farmId locationType:locType masterUserId:masterUid];
                    });
                }
            }
            if (isOwnChickenAway) {
                return;
            }
            
            // Step 3: 自家小鸡在家，检查饭盆状态；若空盆则投喂并在 2.2s 后重查状态以衔接雇佣
            if (isEating) {
                NSInteger hours = countdown / 3600;
                NSInteger minutes = (countdown % 3600) / 60;
                NSInteger seconds = countdown % 60;
                NSLog(@"🐔 [蚂蚁庄园·小鸡状态] 正在进食中 | 盆内:%ld/%ldg | 倒计时:%02ld:%02ld:%02ld | 饲料存量:%ldg", (long)foodInTrough, (long)foodLimit, (long)hours, (long)minutes, (long)seconds, (long)foodStock);
                
                static NSTimeInterval lastEatLogTime = 0;
                NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                if (now - lastEatLogTime > 30) {
                    lastEatLogTime = now;
                    if (countdown > 0) {
                        [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：小鸡正在进食中（盆内余粮 %ldg / 倒计时 %02ld:%02ld:%02ld / 背包存量 %ldg），暂无需喂食", (long)foodInTrough, (long)hours, (long)minutes, (long)seconds, (long)foodStock]];
                    } else {
                        [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：小鸡正在进食中（背包存量 %ldg），暂无需喂食", (long)foodStock]];
                    }
                }
            } else {
                NSLog(@"🐔 [蚂蚁庄园·小鸡状态] 饭盆空闲 | 盆内:%ld/%ldg | 饲料存量:%ldg", (long)foodInTrough, (long)foodLimit, (long)foodStock);
                double feedDelay = didKickThief ? 1.5 : 0.2;
                if (foodStock >= 180) {
                    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：检测到小鸡在家且饭盆空闲（盆内 %ldg / 背包存量 %ldg），正在自动投喂 180g 饲料...", (long)foodInTrough, (long)foodStock]];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(feedDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self feedManorChicken];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            [self enterManorFarm];
                        });
                    });
                } else if (foodStock > 0) {
                    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：检测到小鸡饭盆空闲，背包存量不足 180g（当前 %ldg），尝试投喂...", (long)foodStock]];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(feedDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self feedManorChicken];
                    });
                } else {
                    [self recordStage:@"蚂蚁庄园：小鸡饭盆空闲，但背包饲料存量为 0g，需先做任务赚饲料"];
                }
                return;
            }
            
            // Step 4: 自家小鸡在家且确认正在进食、有效小鸡数 < 3、背包饲料 >= 50g 时自动雇佣好友小鸡
            if (isEating && validChickenCount > 0 && validChickenCount < 3 && foodStock >= 50) {
                NSInteger needed = 3 - validChickenCount;
                double hireDelay = didKickThief ? 1.8 : 0.4;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hireDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self startManorHireChickenScanWithNeededCount:needed];
                });
            }
        }
        
        // B. 每日连续签到 (signList)
        NSDictionary *signDict = [resData[@"signList"] isKindOfClass:NSDictionary.class] ? resData[@"signList"] : ([dict[@"signList"] isKindOfClass:NSDictionary.class] ? dict[@"signList"] : nil);
        if (signDict) {
            NSArray *signs = [signDict[@"signList"] isKindOfClass:NSArray.class] ? signDict[@"signList"] : nil;
            NSString *today = getCurrentDateString();
            BOOL todaySigned = NO;
            NSInteger contDays = 0;
            NSInteger award = 180;
            for (NSDictionary *s in signs) {
                if ([s isKindOfClass:NSDictionary.class]) {
                    if ([s[@"signKey"] isEqualToString:today]) {
                        todaySigned = [s[@"signed"] boolValue];
                        award = [s[@"awardCount"] integerValue] ?: 180;
                    }
                    if (s[@"currentContinuousCount"]) {
                        contDays = [s[@"currentContinuousCount"] integerValue];
                    }
                }
            }
            if (todaySigned) {
                static NSString *lastLoggedSignKey = nil;
                if (![lastLoggedSignKey isEqualToString:today]) {
                    lastLoggedSignKey = [today copy];
                    [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：今日已连续签到（已连签 %ld 天），已稳拿 %ldg 饲料", (long)contDays, (long)award]];
                    [[NSUserDefaults standardUserDefaults] setObject:today forKey:@"lastManorSignDate"];
                }
            } else {
                [self signManorDaily];
            }
        }
        
        // C. 任务列表解析与驱动 (farmTaskList)：先精准区分“装扮抽抽乐任务”与“常规饲料任务”，杜绝互相串线
        NSArray *taskList = [resData[@"farmTaskList"] isKindOfClass:NSArray.class] ? resData[@"farmTaskList"] : ([dict[@"farmTaskList"] isKindOfClass:NSArray.class] ? dict[@"farmTaskList"] : nil);
        if (taskList.count > 0) {
            NSString *detectedDrawScene = nil;
            if ([manorRespId containsString:@"rpc_manor_draw_list_ip_"]) {
                detectedDrawScene = @"ANTFARM_IP_DRAW_TASK";
            } else if ([manorRespId containsString:@"rpc_manor_draw_list_daily_"]) {
                detectedDrawScene = @"ANTFARM_DAILY_DRAW_TASK";
            } else {
                for (id tObj in taskList) {
                    if (![tObj isKindOfClass:NSDictionary.class]) continue;
                    NSString *tsc = [NSString stringWithFormat:@"%@", tObj[@"taskSceneCode"] ?: @""];
                    NSString *at = [NSString stringWithFormat:@"%@", tObj[@"awardType"] ?: @""];
                    if ([tsc isEqualToString:@"ANTFARM_IP_DRAW_TASK"] || [tsc isEqualToString:@"ANTFARM_DAILY_DRAW_TASK"]) {
                        detectedDrawScene = tsc;
                        break;
                    }
                    if ([at containsString:@"DRAW"] || [at containsString:@"TIMES"]) {
                        detectedDrawScene = sManorDrawListPendingScene.length ? sManorDrawListPendingScene : @"ANTFARM_DAILY_DRAW_TASK";
                        break;
                    }
                }
            }
            if (detectedDrawScene.length) {
                [self handleManorDrawTaskList:taskList taskSceneCode:detectedDrawScene];
            } else {
                [self handleManorTaskList:taskList];
            }
        } else if (taskList != nil && [manorRespId containsString:@"rpc_manor_draw_list_"]) {
            BOOL isEmptyIp = [manorRespId containsString:@"rpc_manor_draw_list_ip_"];
            [self queryManorDrawMachineActivityForScene:(isEmptyIp ? @"ipDrawMachine" : @"dailyDrawMachine")
                                             otherScene:(isEmptyIp ? @"dailyDrawMachine" : @"ipDrawMachine")];
        }
        
        // D. 气泡检查 (bubbleConfig)
        id bubbleConfig = resData[@"bubbleConfig"] ?: dict[@"bubbleConfig"];
        if ([bubbleConfig isKindOfClass:NSDictionary.class]) {
            NSString *bubbleType = bubbleConfig[@"bubbleType"];
            if ([bubbleType isEqualToString:@"NEW_DAILY_MANURE"]) {
                NSDictionary *dailyManure = [resData[@"dailyManure"] isKindOfClass:NSDictionary.class] ? resData[@"dailyManure"] : ([dict[@"dailyManure"] isKindOfClass:NSDictionary.class] ? dict[@"dailyManure"] : nil);
                BOOL canCollect = dailyManure ? [dailyManure[@"canCollect"] boolValue] : YES;
                NSString *today = getCurrentDateString();
                if (!canCollect) {
                    self.lastManorManureCollectDate = today;
                    NSLog(@"🐔 [蚂蚁庄园] 小鸡今日肥料已全部领取完毕 (canCollect=NO)");
                } else if (![self.lastManorManureCollectDate isEqualToString:today]) {
                    [self recordStage:@"蚂蚁庄园：检测到小鸡已拉出农场肥料，正在自动收取..."];
                    [self collectManorChickenManure];
                }
            }
        }
        
        // E. 领饲料奖励回包处理 (receiveFarmTaskAward)
        NSString *opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: (self.lastRpcOperationType ?: @""))];
        if (resData[@"haveAddFoodStock"] || [opType containsString:@"receiveFarmTaskAward"]) {
            NSInteger addFood = [resData[@"haveAddFoodStock"] integerValue];
            NSInteger curFood = [resData[@"foodStock"] integerValue];
            if (addFood > 0) {
                if (curFood > 0) self.lastManorFoodStock = curFood;
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：成功领取饲料 +%ldg（背包存量 %ldg）", (long)addFood, (long)(curFood > 0 ? curFood : self.lastManorFoodStock)]];
            } else if ([resData[@"memo"] isEqualToString:@"SUCCESS"] || [dict[@"memo"] isEqualToString:@"SUCCESS"]) {
                if (curFood > 0) self.lastManorFoodStock = curFood;
                [self recordStage:@"蚂蚁庄园：成功领取饲料奖励"];
            }
        }
        
        // G. 投喂小鸡回包处理 (feedAnimal)
        if ([opType containsString:@"feedAnimal"] && ([resData[@"memo"] isEqualToString:@"SUCCESS"] || [dict[@"memo"] isEqualToString:@"SUCCESS"] || [resData[@"resultCode"] isEqualToString:@"100"] || [dict[@"resultCode"] isEqualToString:@"100"] || resData[@"foodStock"] != nil)) {
            self.isManorChickenEating = YES;
            NSInteger curFood = [resData[@"foodStock"] integerValue];
            if (curFood > 0 || resData[@"foodStock"] != nil) {
                NSInteger prevFood = self.lastManorFoodStock;
                self.lastManorFoodStock = curFood;
                NSInteger fed = (prevFood > curFood && prevFood > 0) ? (prevFood - curFood) : 180;
                [self recordStage:[NSString stringWithFormat:@"蚂蚁庄园：小鸡投喂成功（消耗 %ldg 饲料，背包剩余 %ldg）", (long)fed, (long)curFood]];
            } else {
                [self recordStage:@"蚂蚁庄园：小鸡投喂成功（已倒入 180g 饲料）"];
            }
        }
    } @catch (NSException *e) {
        NSLog(@"[AntForestPort] Exception in handleManorResponse: %@", e);
    }
}

static void extractFarmTasksRecursive(id obj, int depth, NSMutableArray *outTasks) {
    if (depth > 6 || !obj || outTasks.count >= 150) return;
    if ([obj isKindOfClass:NSArray.class]) {
        NSArray *arr = (NSArray *)obj;
        for (id child in arr) {
            if ([child isKindOfClass:NSDictionary.class]) {
                NSDictionary *d = (NSDictionary *)child;
                if (d[@"ongoing"] && ![d[@"ongoing"] boolValue]) {
                    // 限时挑战步骤未解锁，跳过此步骤及其下所有子任务
                    continue;
                }
                if (d[@"taskBaseInfo"] && [d[@"taskBaseInfo"] isKindOfClass:NSDictionary.class]) {
                    if (![outTasks containsObject:d]) {
                        [outTasks addObject:d];
                    }
                } else if (d[@"taskType"] || d[@"taskId"] || d[@"iepTaskId"] || d[@"deliveryId"] ||
                    (d[@"actionType"] && (d[@"awardCount"] || d[@"bizInfo"] || d[@"awardNum"] || d[@"taskDisplayConfig"]))) {
                    if (![outTasks containsObject:d]) {
                        [outTasks addObject:d];
                    }
                }
                extractFarmTasksRecursive(d, depth + 1, outTasks);
            } else if ([child isKindOfClass:NSArray.class]) {
                extractFarmTasksRecursive(child, depth + 1, outTasks);
            }
        }
    } else if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        if (d[@"ongoing"] && ![d[@"ongoing"] boolValue]) {
            // 限时挑战未解锁分组/步骤，跳过
            return;
        }
        [d enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
            if (!val || val == (id)kCFNull) return;
            if ([val isKindOfClass:NSDictionary.class] || [val isKindOfClass:NSArray.class]) {
                extractFarmTasksRecursive(val, depth + 1, outTasks);
            }
        }];
    }
}

- (void)handleFarmResponse:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return;
    @try {
        initDailyTaskCache();
        NSDictionary *data = dict;
        if (data[@"resData"] && [data[@"resData"] isKindOfClass:NSDictionary.class]) {
            data = data[@"resData"];
        }
        
        // 提前拦截明显属于蚂蚁森林/神奇物种/新版保护地的回包，避免 farmBridge 常驻时误路由触发冗余解析
        BOOL hasFarmSpecificField = (data[@"manureFactory"] || dict[@"manureFactory"] ||
                                     data[@"signTaskInfo"] || dict[@"signTaskInfo"] ||
                                     data[@"balloonCooper"] || dict[@"balloonCooper"] ||
                                     data[@"helpFarmChannelConfig"] || dict[@"helpFarmChannelConfig"]);
        if (!hasFarmSpecificField &&
            (data[@"forestTasksNew"] || dict[@"forestTasksNew"] ||
             data[@"taskGroupInfoList"] || dict[@"taskGroupInfoList"] ||
             ([data[@"data"] isKindOfClass:NSDictionary.class] && data[@"data"][@"taskGroupInfoList"]) ||
             data[@"totalDiceCount"] != nil || dict[@"totalDiceCount"] != nil ||
             data[@"drawEntranceVO"] || dict[@"drawEntranceVO"])) {
            return;
        }
        
        // 打印顶层主要特征 Key
        NSMutableArray<NSString *> *topKeys = [NSMutableArray array];
        for (id k in dict.allKeys) {
            if ([k isKindOfClass:NSString.class]) [topKeys addObject:k];
        }
        NSLog(@"🌾 [芭芭农场·回包探针] 顶层Keys: [%@]", [topKeys componentsJoinedByString:@", "]);
        
        NSString *memo = [NSString stringWithFormat:@"%@", dict[@"memo"] ?: (dict[@"resultDesc"] ?: (data[@"memo"] ?: (data[@"resultDesc"] ?: @"")))];
        NSString *resCode = [NSString stringWithFormat:@"%@", dict[@"resultCode"] ?: (dict[@"code"] ?: (data[@"resultCode"] ?: (data[@"code"] ?: @"")))];
        if ([resCode isEqualToString:@"WateringTimeLimitError"] || [memo containsString:@"施肥次数已经用完"]) {
            [self recordStage:@"芭芭农场：今日施肥次数已达上限，明日再来"];
        }
        
        // 1. 小鸡肥料探测与处理
        NSDictionary *factory = [data[@"manureFactory"] isKindOfClass:NSDictionary.class] ? data[@"manureFactory"] : ([dict[@"manureFactory"] isKindOfClass:NSDictionary.class] ? dict[@"manureFactory"] : nil);
        if ([factory isKindOfClass:NSDictionary.class]) {
            BOOL canCollect = [factory[@"canCollect"] respondsToSelector:@selector(boolValue)] ? [factory[@"canCollect"] boolValue] : NO;
            NSDictionary *manure = [factory[@"manure"] isKindOfClass:NSDictionary.class] ? factory[@"manure"] : nil;
            NSArray *potList = [manure[@"manurePotList"] isKindOfClass:NSArray.class] ? manure[@"manurePotList"] : ([data[@"manurePotList"] isKindOfClass:NSArray.class] ? data[@"manurePotList"] : nil);
            NSInteger totalManure = 0;
            NSMutableArray<NSString *> *potNos = [NSMutableArray array];
            for (NSDictionary *pot in potList) {
                if ([pot isKindOfClass:NSDictionary.class]) {
                    totalManure += [pot[@"manurePotNum"] respondsToSelector:@selector(integerValue)] ? [pot[@"manurePotNum"] integerValue] : 0;
                    NSString *pNo = [pot[@"manurePotNO"] isKindOfClass:NSString.class] ? pot[@"manurePotNO"] : @"";
                    if (pNo.length) [potNos addObject:pNo];
                }
            }
            NSInteger displayManure = totalManure > 1000 ? (totalManure / 1000) : totalManure;
            NSLog(@"🌾 [芭芭农场·小鸡肥料] 状态:【%@】| 可收肥料: %ld 肥 | 肥料锅数: %lu", canCollect ? @"可收取" : @"生产中", (long)displayManure, (unsigned long)potList.count);
            static NSTimeInterval sLastManureLogAt = 0;
            NSTimeInterval nowM = [[NSDate date] timeIntervalSince1970];
            if (nowM - sLastManureLogAt >= 10.0) {
                sLastManureLogAt = nowM;
                [self recordStage:[NSString stringWithFormat:@"芭芭农场：庄园小鸡肥料状态【%@】，可收取约 %ld 肥", canCollect ? @"可领取" : @"生产中/未满", (long)displayManure]];
            }
            
            if (canCollect && self.enableAutoFarmTasks) {
                if (potNos.count > 0) {
                    static NSTimeInterval sLastFarmPotCollectAt = 0;
                    if (nowM - sLastFarmPotCollectAt >= 15.0) {
                        sLastFarmPotCollectAt = nowM;
                        PSDJsBridge *fBridge = self.farmBridge ?: self.jsBridge;
                        if (fBridge) {
                            NSString *tsP = [NSString stringWithFormat:@"%ld", (long)(nowM * 1000)];
                            NSString *urlP = [self effectiveUrlForBridge:fBridge] ?: [self effectiveUrlForSceneCode:@"BABA_FARM"];
                            NSString *joinedNos = [potNos componentsJoinedByString:@","];
                            NSString *argPot = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.collectManurePot\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"manurePotNOs\":\"%@\",\"requestType\":\"NORMAL\",\"sceneCode\":\"ANTFARM\",\"source\":\"H5\",\"version\":\"1.8.2302070202.46\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", joinedNos, tsP, [AntForestManager getNumberRandom:15]];
                            [self recordStage:[NSString stringWithFormat:@"芭芭农场：正在收取庄园小鸡肥料（约 %ld 肥）...", (long)displayManure]];
                            [self safeFlushBridge:fBridge message:argPot url:urlP];
                        }
                    }
                } else {
                    [self collectFarmChickenManure];
                }
            }
        }
        
        // 2. 连续签到探测与处理
        NSDictionary *signInfo = [data[@"signTaskInfo"] isKindOfClass:NSDictionary.class] ? data[@"signTaskInfo"] : ([dict[@"signTaskInfo"] isKindOfClass:NSDictionary.class] ? dict[@"signTaskInfo"] : nil);
        if ([signInfo isKindOfClass:NSDictionary.class]) {
            NSInteger contCount = [signInfo[@"continuousCount"] respondsToSelector:@selector(integerValue)] ? [signInfo[@"continuousCount"] integerValue] : 0;
            NSArray *list = [signInfo[@"list"] isKindOfClass:NSArray.class] ? signInfo[@"list"] : nil;
            NSLog(@"🌾 [芭芭农场·连续签到] 已连续签到 %ld 天，周期列表 %lu 项", (long)contCount, (unsigned long)list.count);
            for (NSUInteger i = 0; i < list.count; i++) {
                NSDictionary *sItem = list[i];
                if (![sItem isKindOfClass:NSDictionary.class]) continue;
                NSString *signKey = [sItem[@"signKey"] isKindOfClass:NSString.class] ? sItem[@"signKey"] : @"";
                BOOL signedToday = [sItem[@"signed"] respondsToSelector:@selector(boolValue)] ? [sItem[@"signed"] boolValue] : NO;
                id awardCount = sItem[@"awardCount"] ?: sItem[@"awardDesc"] ?: @"奖励";
                NSLog(@"🌾 [农场签到 %lu/%lu] 日期: %@ | 状态: %@ | 奖励: %@", (unsigned long)(i+1), (unsigned long)list.count, signKey, signedToday ? @"已签" : @"待签", awardCount);
                
                NSString *todayStr = getCurrentDateString();
                if (!signedToday && [signKey isEqualToString:todayStr]) {
                    [self recordStage:[NSString stringWithFormat:@"芭芭农场：探测到今日连续签到（%@），正在自动签到...", signKey]];
                    if (self.enableAutoFarmTasks) {
                        [self signFarmDailyWithKey:signKey];
                    }
                }
            }
        }
        
        // 3. 淘宝农场热气球
        NSDictionary *balloon = [data[@"balloonCooper"] isKindOfClass:NSDictionary.class] ? data[@"balloonCooper"] : ([dict[@"balloonCooper"] isKindOfClass:NSDictionary.class] ? dict[@"balloonCooper"] : nil);
        if ([balloon isKindOfClass:NSDictionary.class]) {
            NSString *status = [balloon[@"status"] isKindOfClass:NSString.class] ? balloon[@"status"] : @"";
            NSString *actId = [balloon[@"activityId"] isKindOfClass:NSString.class] ? balloon[@"activityId"] : @"";
            NSString *awardCount = @"2400";
            id ext = balloon[@"extend"];
            if ([ext isKindOfClass:NSString.class]) {
                NSData *ed = [(NSString *)ext dataUsingEncoding:NSUTF8StringEncoding];
                NSDictionary *eDict = ed ? [NSJSONSerialization JSONObjectWithData:ed options:0 error:nil] : nil;
                if ([eDict isKindOfClass:NSDictionary.class] && eDict[@"awardCount"]) awardCount = [NSString stringWithFormat:@"%@", eDict[@"awardCount"]];
            }
            NSLog(@"🌾 [芭芭农场·淘宝热气球] 活动: %@ | 状态: %@ | 奖励: %@ 肥", actId, status, awardCount);
            [self recordStage:[NSString stringWithFormat:@"芭芭农场：淘宝热气球【%@】，奖励 %@ 肥", [status isEqualToString:@"TODO"] ? @"去逛逛" : status, awardCount]];
        }
        
        // 4. 深度扫描提取任务列表（彻底杜绝单行截断与 Block 递归野指针）
        NSMutableArray *rawFoundTasks = [NSMutableArray array];
        extractFarmTasksRecursive(dict, 0, rawFoundTasks);
        
        // 严格过滤掉非芭芭农场场景（森林/AI摸鱼/神奇物种/神奇海洋/庄园/大富翁）的任务，防止 farmBridge 常驻时误报“探测到 N 个任务”
        NSMutableArray *allFoundTasks = [NSMutableArray array];
        for (id rawTask in rawFoundTasks) {
            if (![rawTask isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *t = (NSDictionary *)rawTask;
            NSDictionary *baseInfo = [t[@"taskBaseInfo"] isKindOfClass:NSDictionary.class] ? t[@"taskBaseInfo"] : nil;
            id rawScene = t[@"sceneCode"] ?: t[@"iepSceneCode"] ?: baseInfo[@"sceneCode"];
            if ([rawScene isKindOfClass:NSString.class] && [(NSString *)rawScene length] > 0) {
                NSString *upperScene = [(NSString *)rawScene uppercaseString];
                if ([upperScene hasPrefix:@"ANTFOREST"] ||
                    [upperScene hasPrefix:@"ANTAIFISH"] ||
                    [upperScene hasPrefix:@"ANTDODO"] ||
                    [upperScene hasPrefix:@"ANTOCEAN"] ||
                    [upperScene hasPrefix:@"ANTMANOR"] ||
                    [upperScene containsString:@"MONOPOLY"] ||
                    [upperScene containsString:@"LEYUAN"] ||
                    [upperScene hasPrefix:@"FOREST_"] ||
                    [upperScene hasPrefix:@"DODO_"] ||
                    [upperScene hasPrefix:@"OCEAN_"]) {
                    continue;
                }
            }
            [allFoundTasks addObject:t];
        }
        
        // 如果发现了任务，逐条格式化打印并调度
        if (allFoundTasks.count > 0) {
            NSLog(@"🌾 [芭芭农场·任务探测] ══════════════ 共发现 %lu 个农场任务 ══════════════", (unsigned long)allFoundTasks.count);
            static NSTimeInterval sLastFarmDetectLogAt = 0;
            NSTimeInterval nowFD = [[NSDate date] timeIntervalSince1970];
            if (nowFD - sLastFarmDetectLogAt >= 6.0) {
                sLastFarmDetectLogAt = nowFD;
                [self recordStage:[NSString stringWithFormat:@"芭芭农场：探测到 %lu 个任务，正在解析列表...", (unsigned long)allFoundTasks.count]];
            }
            
            NSMutableArray<NSDictionary *> *tasksToQueue = [NSMutableArray array];
            for (NSUInteger idx = 0; idx < allFoundTasks.count; idx++) {
                id rawTask = allFoundTasks[idx];
                if (![rawTask isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *t = (NSDictionary *)rawTask;
                
                id baseInfo = [t[@"taskBaseInfo"] isKindOfClass:NSDictionary.class] ? t[@"taskBaseInfo"] : nil;
                id rawTaskType = t[@"taskType"] ?: t[@"taskId"] ?: t[@"iepTaskId"] ?: t[@"deliveryId"] ?: [baseInfo objectForKey:@"taskType"];
                if (!rawTaskType && [t[@"taobaoTaskParams"] isKindOfClass:NSDictionary.class]) {
                    rawTaskType = t[@"taobaoTaskParams"][@"deliveryId"] ?: t[@"taobaoTaskParams"][@"implId"];
                }
                NSString *taskType = @"";
                if ([rawTaskType isKindOfClass:NSString.class]) {
                    taskType = (NSString *)rawTaskType;
                } else if ([rawTaskType respondsToSelector:@selector(stringValue)]) {
                    taskType = [rawTaskType stringValue];
                }
                if ([taskType containsString:@"POP"] || [taskType containsString:@"MIGRATE"]) {
                    continue;
                }
                
                id rawScene = t[@"sceneCode"] ?: t[@"iepSceneCode"] ?: [baseInfo objectForKey:@"sceneCode"];
                if (!rawScene && [t[@"taobaoTaskParams"] isKindOfClass:NSDictionary.class]) {
                    rawScene = t[@"taobaoTaskParams"][@"sceneId"];
                }
                NSString *sceneCode = @"";
                if ([rawScene isKindOfClass:NSString.class]) {
                    sceneCode = (NSString *)rawScene;
                } else if ([rawScene respondsToSelector:@selector(stringValue)]) {
                    sceneCode = [rawScene stringValue];
                }
                if (!sceneCode.length) sceneCode = @"ANTFARM_ORCHARD_TASK_V2";
                
                NSString *taskStatus = [t[@"taskStatus"] isKindOfClass:NSString.class] ? t[@"taskStatus"] : ([t[@"status"] isKindOfClass:NSString.class] ? t[@"status"] : ([baseInfo[@"taskStatus"] isKindOfClass:NSString.class] ? baseInfo[@"taskStatus"] : @""));
                NSString *actionType = [t[@"actionType"] isKindOfClass:NSString.class] ? t[@"actionType"] : ([baseInfo[@"actionType"] isKindOfClass:NSString.class] ? baseInfo[@"actionType"] : @"");
                
                NSDictionary *displayConfig = [t[@"taskDisplayConfig"] isKindOfClass:NSDictionary.class] ? t[@"taskDisplayConfig"] : ([baseInfo[@"taskDisplayConfig"] isKindOfClass:NSDictionary.class] ? baseInfo[@"taskDisplayConfig"] : nil);
                
                NSString *awardCount = @"";
                id rawAward = displayConfig[@"confAwardCount"] ?: displayConfig[@"awardCount"] ?: t[@"awardCount"] ?: t[@"awardNum"] ?: [baseInfo objectForKey:@"awardCount"];
                if ([rawAward isKindOfClass:NSString.class]) {
                    awardCount = (NSString *)rawAward;
                } else if ([rawAward respondsToSelector:@selector(stringValue)]) {
                    awardCount = [rawAward stringValue];
                }
                
                NSDictionary *bizInfo = nil;
                id rawBiz = t[@"bizInfo"] ?: t[@"deliveryBenefitInfo"] ?: [baseInfo objectForKey:@"bizInfo"];
                if ([rawBiz isKindOfClass:NSDictionary.class]) {
                    bizInfo = rawBiz;
                } else if ([rawBiz isKindOfClass:NSString.class]) {
                    NSData *bd = [(NSString *)rawBiz dataUsingEncoding:NSUTF8StringEncoding];
                    if (bd) {
                        id parsed = [NSJSONSerialization JSONObjectWithData:bd options:0 error:nil];
                        if ([parsed isKindOfClass:NSDictionary.class]) bizInfo = parsed;
                    }
                }
                
                id rawTitle = displayConfig[@"title"] ?: bizInfo[@"taskTitle"] ?: bizInfo[@"title"] ?: t[@"title"] ?: t[@"taskTitle"] ?: [baseInfo objectForKey:@"taskTitle"] ?: taskType;
                NSString *taskTitle = [rawTitle isKindOfClass:NSString.class] ? (NSString *)rawTitle : ([rawTitle respondsToSelector:@selector(stringValue)] ? [rawTitle stringValue] : @"");
                if (!taskTitle.length) taskTitle = taskType;
                NSDictionary *taskRights = [t[@"taskRights"] isKindOfClass:NSDictionary.class] ? t[@"taskRights"] : ([baseInfo[@"taskRights"] isKindOfClass:NSDictionary.class] ? baseInfo[@"taskRights"] : nil);
                NSInteger rTimes = [taskRights[@"rightsTimes"] integerValue];
                if (rTimes <= 0 && t[@"rightsTimes"]) rTimes = [t[@"rightsTimes"] integerValue];
                if (rTimes <= 0 && baseInfo[@"rightsTimes"]) rTimes = [baseInfo[@"rightsTimes"] integerValue];
                NSInteger rLimit = [taskRights[@"rightsTimesLimit"] integerValue];
                if (rLimit <= 0 && t[@"rightsTimesLimit"]) rLimit = [t[@"rightsTimesLimit"] integerValue];
                if (rLimit <= 0 && baseInfo[@"rightsTimesLimit"]) rLimit = [baseInfo[@"rightsTimesLimit"] integerValue];
                if (rLimit > 1 && ![taskTitle containsString:@"/"]) {
                    taskTitle = [NSString stringWithFormat:@"%@ (%ld/%ld)", taskTitle, (long)MIN(rTimes + 1, rLimit), (long)rLimit];
                }
                
                id rawBtn = displayConfig[@"todoBtn"] ?: displayConfig[@"completeBtn"] ?: bizInfo[@"taskJumpBtn"] ?: t[@"btnText"] ?: t[@"buttonText"] ?: t[@"actionText"] ?: @"";
                NSString *taskJumpBtn = [rawBtn isKindOfClass:NSString.class] ? (NSString *)rawBtn : ([rawBtn respondsToSelector:@selector(stringValue)] ? [rawBtn stringValue] : @"");
                NSString *awardDesc = awardCount.length ? [NSString stringWithFormat:@"%@肥", awardCount] : @"肥料奖励";
                
                NSLog(@"🌾 [农场任务 %lu/%lu] 标题:【%@】| 标识: %@ | 状态: %@ | 按钮:【%@】| 奖励: %@",
                      (unsigned long)(idx + 1), (unsigned long)allFoundTasks.count,
                      taskTitle, taskType, taskStatus, taskJumpBtn, awardDesc);
                
                [self recordProbeLog:[NSString stringWithFormat:@"[芭芭农场 %lu/%lu] 标题:%@ | 标识:%@ | 状态:%@ | 按钮:%@ | 奖励:%@",
                                      (unsigned long)(idx + 1), (unsigned long)allFoundTasks.count,
                                      taskTitle, taskType, taskStatus, taskJumpBtn, awardDesc]];
                
                if (!self.enableAutoFarmTasks) continue;
                
                BOOL isContainer = ([t[@"childTaskList"] isKindOfClass:NSArray.class] && [(NSArray *)t[@"childTaskList"] count] > 0) ||
                                   ([t[@"subTaskList"] isKindOfClass:NSArray.class] && [(NSArray *)t[@"subTaskList"] count] > 0);
                
                NSString *taskKey = [NSString stringWithFormat:@"%@:%@", sceneCode, taskType];
                BOOL isMulti = [actionType isEqualToString:@"MULTI_STAGE"] || (rLimit > 1 && rTimes < rLimit) || isMultiStageIncompleteTask(taskTitle, 0, 0) || isMultiStageTaskFromDict(t, nil, bizInfo ?: displayConfig);
                
                if (isMulti || [taskType containsString:@"FLOATBALL"] || [taskType containsString:@"ncly"] || [taskTitle containsString:@"玩一玩"] || [taskTitle containsString:@"小游戏"] || [taskTitle containsString:@"游戏"] || [taskStatus isEqualToString:@"TODO"]) {
                    @synchronized(self) {
                        if ([gDailyCompletedTasks containsObject:taskKey]) {
                            [gDailyCompletedTasks removeObject:taskKey];
                        }
                        saveDailyTaskCache();
                    }
                }
                
                if ([taskStatus isEqualToString:@"RECEIVED"]) {
                    @synchronized(self) {
                        if (taskKey.length) {
                            [gDailyCompletedTasks addObject:taskKey];
                            if (gFarmTaskRetryCounts[taskKey]) {
                                [gFarmTaskRetryCounts removeObjectForKey:taskKey];
                            }
                            saveDailyTaskCache();
                        }
                    }
                    continue;
                }
                
                BOOL isTodo = [taskStatus isEqualToString:@"TODO"] || [taskStatus isEqualToString:@"INIT"] || [taskStatus isEqualToString:@"SIGN"];
                BOOL canClaim = !isTodo && ([taskStatus isEqualToString:@"FINISHED"] ||
                                [taskStatus isEqualToString:@"CAN_RECEIVE"] ||
                                (([taskJumpBtn containsString:@"领"] && ![taskJumpBtn containsString:@"去领"] && ![taskJumpBtn containsString:@"去逛"]) && ![taskStatus isEqualToString:@"RECEIVED"]));
                
                if (canClaim) {
                    NSString *plantType = [t[@"taskPlantType"] isKindOfClass:NSString.class] ? t[@"taskPlantType"] : @"";
                    if (plantType.length && taskType.length) {
                        // orchardListTask 已完成任务专属领奖通道：com.alipay.antfarm.triggerTbTask
                        PSDJsBridge *tbBridge = self.farmBridge ?: self.jsBridge;
                        if (tbBridge) {
                            NSString *tsTb = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                            NSString *urlTb = [self effectiveUrlForBridge:tbBridge] ?: [self effectiveUrlForSceneCode:@"ANTFARM_ORCHARD_TASK_V2"];
                            NSString *argTb = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"com.alipay.antfarm.triggerTbTask\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"requestType\":\"NORMAL\",\"sceneCode\":\"ORCHARD\",\"source\":\"ch_appcenter__chsub_9patch\",\"taskId\":\"%@\",\"taskPlantType\":\"%@\",\"version\":\"20250812.01\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]", taskType, plantType, tsTb, [AntForestManager getNumberRandom:15]];
                            [self recordStage:[NSString stringWithFormat:@"芭芭农场：领取已完成任务“%@”肥料（triggerTbTask）", taskTitle]];
                            [self safeFlushBridge:tbBridge message:argTb url:urlTb];
                        }
                    }
                    @synchronized(self) {
                        if ([gDailyCompletedTasks containsObject:taskKey]) [gDailyCompletedTasks removeObject:taskKey];
                        if ([gDailyFailedTasks containsObject:taskKey]) [gDailyFailedTasks removeObject:taskKey];
                        if (gFarmTaskRetryCounts[taskKey]) {
                            [gFarmTaskRetryCounts removeObjectForKey:taskKey];
                        }
                        saveDailyTaskCache();
                    }
                    [tasksToQueue addObject:@{
                        @"action": @"receive",
                        @"taskType": taskType,
                        @"sceneCode": sceneCode,
                        @"title": taskTitle,
                        @"awardName": awardDesc,
                        @"scenePrefix": @"芭芭农场",
                        @"isMultiStage": @(isMulti),
                        @"stageIndex": @(rTimes)
                    }];
                } else if (!isContainer &&
                           ![actionType isEqualToString:@"SPREAD_MANURE"] &&
                           ![actionType isEqualToString:@"ANTFARM_COLLECT_MANURE"] &&
                           ![taskType isEqualToString:@"ANTFARM_COLLECT_MANURE"] &&
                           isTodo) {
                    BOOL isSafe = isSafeFarmTask(taskType, taskTitle);
                    if (isSafe) {
                        NSString *retryKey = isMulti ? [NSString stringWithFormat:@"%@:stage_%ld", taskKey, (long)rTimes] : taskKey;
                        @synchronized(self) {
                            if ([gDailyFailedTasks containsObject:taskKey]) {
                                continue;
                            }
                            NSInteger retries = [gFarmTaskRetryCounts[retryKey] integerValue];
                            if (retries >= 1) {
                                NSLog(@"🌾 [芭芭农场] 任务【%@】(%@) 已尝试执行但服务端仍未完成，自动标记今日跳过避免重复刷屏", taskTitle, retryKey);
                                [gDailyFailedTasks addObject:taskKey];
                                saveDailyTaskCache();
                                continue;
                            }
                            if (!isMulti && [gDailyCompletedTasks containsObject:taskKey] && ![taskStatus isEqualToString:@"TODO"]) {
                                continue;
                            }
                        }
                        NSInteger seconds = extractTaskBrowseSeconds(t, displayConfig ?: bizInfo, taskTitle);
                        if (seconds <= 0) {
                            BOOL isInstantAction = [actionType isEqualToString:@"TRIGGER"] || [actionType isEqualToString:@"ADD_HOME"] || [actionType isEqualToString:@"PUSH_SUBSCRIBE"];
                            seconds = isInstantAction ? 0 : 3;
                        }
                        id rawJump = displayConfig[@"targetUrl"] ?: bizInfo[@"targetUrl"] ?: bizInfo[@"jumpUrl"] ?: t[@"targetUrl"] ?: t[@"jumpUrl"];
                        NSString *jumpUrl = [rawJump isKindOfClass:NSString.class] ? (NSString *)rawJump : @"";
                        [tasksToQueue addObject:@{
                            @"action": (seconds > 0) ? @"browse" : @"finish",
                            @"taskType": taskType,
                            @"sceneCode": sceneCode,
                            @"title": taskTitle,
                            @"awardName": awardDesc,
                            @"browseSeconds": @(seconds),
                            @"jumpUrl": jumpUrl,
                            @"scenePrefix": @"芭芭农场",
                            @"isMultiStage": @(isMulti),
                            @"stageIndex": @(rTimes)
                        }];
                    }
                }
            }
            
            if (tasksToQueue.count > 0) {
                BOOL shouldStart = NO;
                @synchronized(self) {
                    if (!vitalityTaskQueue) vitalityTaskQueue = [NSMutableArray array];
                    for (NSDictionary *task in tasksToQueue) {
                        NSString *tk = [NSString stringWithFormat:@"%@:%@:%@", task[@"sceneCode"], task[@"taskType"], task[@"action"]];
                        BOOL already = NO;
                        for (NSDictionary *q in vitalityTaskQueue) {
                            NSString *qk = [NSString stringWithFormat:@"%@:%@:%@", q[@"sceneCode"], q[@"taskType"], q[@"action"]];
                            if ([qk isEqualToString:tk]) { already = YES; break; }
                        }
                        if (!already) [vitalityTaskQueue addObject:task];
                    }
                    if (!vitalityTaskRunning && vitalityTaskQueue.count > 0) {
                        vitalityTaskRunning = YES;
                        shouldStart = YES;
                    }
                }
                if (shouldStart) {
                    [self recordStage:[NSString stringWithFormat:@"芭芭农场：规划 %lu 项待完成与领肥料操作", (unsigned long)tasksToQueue.count]];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                        [self executeNextVitalityTask];
                    });
                } else {
                    [self recordStage:[NSString stringWithFormat:@"芭芭农场：已追加 %lu 项肥料任务至执行队列", (unsigned long)tasksToQueue.count]];
                }
            } else {
                if (allFoundTasks.count > 0) {
                    NSLog(@"[AntForestPort] 芭芭农场：当前所有任务奖励已全部领取完毕");
                }
            }
        }
        
        // 5. 自动在 Web 页面上领取当前所有可见的“领取”按钮
        if (self.enableAutoFarmTasks) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self claimAllVisibleFarmRewardsOnWebView];
            });
        }
    } @catch (NSException *e) {
        NSLog(@"[AntForestPort][FarmTask] Exception in handleFarmResponse: %@", e);
    }
}

    


static NSMutableArray<NSString *> *oceanQueue = nil;
static NSString *oceanCurrentUserId = nil;
static BOOL oceanRunning = NO;
static NSUInteger oceanRequestToken = 0;
static NSUInteger oceanCleanedInCurrentRound = 0;
static const NSUInteger kOceanMaxCleanPerRound = 20;

- (void)oceanStopWithReason:(NSString *)reason {
    oceanRunning = NO;
    oceanCurrentUserId = nil;
    oceanRequestToken++;
    [oceanQueue removeAllObjects];
    if (reason.length) [self recordStage:[NSString stringWithFormat:@"神奇海洋 · %@", reason]];
}

- (void)oceanSendNext {
    if (!isWithinTaskActiveHours()) {
        oceanRunning = NO;
        oceanCurrentUserId = nil;
        [oceanQueue removeAllObjects];
        return;
    }
    NSTimeInterval nowOceanTs = [[NSDate date] timeIntervalSince1970];
    if (nowOceanTs < sOceanRiskCooldownUntil) {
        if (oceanRunning) [self oceanStopWithReason:@"神奇海洋风控冷却中"];
        return;
    }
    id bridge = self.oceanBridge ?: self.jsBridge;
    if (!self.enableCleanOcean || !bridge) {
        if (oceanRunning) [self oceanStopWithReason:@"任务已停止或桥接不可用"];
        return;
    }
    
    NSString *today = getCurrentDateString();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![[defaults stringForKey:@"oceanCleanedDate"] isEqualToString:today]) {
        [defaults setObject:today forKey:@"oceanCleanedDate"];
        [defaults setObject:@[] forKey:@"oceanCleanedFriendsToday"];
        [defaults setBool:NO forKey:@"oceanLimitReachedToday"];
    }
    NSArray *cleanedArr = [defaults arrayForKey:@"oceanCleanedFriendsToday"] ?: @[];
    NSMutableSet *cleanedSet = [NSMutableSet setWithArray:cleanedArr];
    if (cleanedSet.count >= 20 || ([defaults boolForKey:@"oceanLimitReachedToday"] && cleanedSet.count >= 20)) {
        [defaults setBool:YES forKey:@"oceanLimitReachedToday"];
        [self recordStage:@"神奇海洋：今日已帮满 20 位好友清理，已达每日上限"];
        oceanRunning = NO;
        oceanCurrentUserId = nil;
        [oceanQueue removeAllObjects];
        return;
    }
    
    if (oceanCleanedInCurrentRound >= kOceanMaxCleanPerRound) {
        [self recordStage:[NSString stringWithFormat:@"神奇海洋：本轮已成功帮助 %lu 位好友清理，稍后下轮继续", (unsigned long)oceanCleanedInCurrentRound]];
        oceanRunning = NO;
        oceanCurrentUserId = nil;
        [oceanQueue removeAllObjects];
        return;
    }
    
    NSString *nextUid = nil;
    while (oceanQueue.count > 0) {
        NSString *candidate = oceanQueue.firstObject;
        [oceanQueue removeObjectAtIndex:0];
        if (candidate.length && ![candidate isEqualToString:self.myUserId] && ![cleanedSet containsObject:candidate]) {
            nextUid = candidate;
            break;
        }
    }
    
    if (!nextUid.length) {
        oceanRunning = NO;
        oceanCurrentUserId = nil;
        return;
    }
    
    oceanRunning = YES;
    oceanCurrentUserId = nextUid;
    NSUInteger token = ++oceanRequestToken;
    
    [self cleanFriendsOcean:nextUid];
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (oceanRunning && token == oceanRequestToken) {
            oceanRunning = NO;
            oceanCurrentUserId = nil;
            double delaySec = 1.8 + (arc4random_uniform(1400) / 1000.0);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (self.enableCleanOcean) [self oceanSendNext];
            });
        }
    });
}

static BOOL oceanPlanLoggedThisRound = NO;

-(void)scanOceanForFriends:(NSArray<NSString *> *)friendIds {
    if (!self.enableCleanOcean || !friendIds.count) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        oceanQueue = [NSMutableArray array];
    });
    
    NSString *today = getCurrentDateString();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![[defaults stringForKey:@"oceanCleanedDate"] isEqualToString:today]) {
        [defaults setObject:today forKey:@"oceanCleanedDate"];
        [defaults setObject:@[] forKey:@"oceanCleanedFriendsToday"];
        [defaults setBool:NO forKey:@"oceanLimitReachedToday"];
    }
    NSArray *cleanedArr = [defaults arrayForKey:@"oceanCleanedFriendsToday"] ?: @[];
    NSMutableSet *cleanedSet = [NSMutableSet setWithArray:cleanedArr];
    if (cleanedSet.count >= 20 || ([defaults boolForKey:@"oceanLimitReachedToday"] && cleanedSet.count >= 20)) return;
    
    NSUInteger added = 0;
    for (NSString *uid in friendIds) {
        if (!uid.length || [uid isEqualToString:self.myUserId]) continue;
        if ([cleanedSet containsObject:uid]) continue;
        if (![oceanQueue containsObject:uid] && ![oceanCurrentUserId isEqualToString:uid]) {
            [oceanQueue addObject:uid];
            added++;
        }
    }
    
    if (!oceanRunning && oceanQueue.count > 0) {
        if (!oceanPlanLoggedThisRound) {
            oceanPlanLoggedThisRound = YES;
            [self recordStage:[NSString stringWithFormat:@"神奇海洋：今日已帮 %lu/20 位好友清理，已规划 %lu 位候选好友（安全随机间隔）", (unsigned long)cleanedSet.count, (unsigned long)oceanQueue.count]];
        }
        [self oceanSendNext];
    }
}

-(void)queryRankPage:(NSInteger)startIndex {
    if (!self.enableAutoCollect || !self.jsBridge) return;
    NSString *version = @"20241025";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate date] timeIntervalSince1970]*1000];
    NSString *randNum = [AntForestManager getNumberRandom:16];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_rank_%@.%@_p%ld", timeStamp, randNum, (long)startIndex];
    self.lastSilentRankCallbackId = callbackId;
    NSString *arg1 = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.queryEnergyRanking\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"rankType\":\"energyRank\",\"periodType\":\"total\",\"version\":\"%@\",\"startIndex\":%ld,\"pageSize\":200,\"contactsStatus\":\"N\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"%@\"}]", version, (long)startIndex, callbackId];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    [self recordStage:[NSString stringWithFormat:@"请求好友排行榜自动翻页（第 %ld-%ld 位）", (long)startIndex + 1, (long)startIndex + 200]];
    [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
}

//查询总排行 可以获取所有人的ID
-(void)queryTotalRank{
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (self.lastPkInteractionTime > 0 && now - self.lastPkInteractionTime < 25.0) {
        [self recordStage:@"诊断 · 好友榜查询延后：用户正在浏览PK榜"];
        return;
    }
    NSString *version = @"20241025";
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:16];
    NSString *callbackId = [NSString stringWithFormat:@"rpc_af_silent_rank_%@.%@", timeStamp, randNum];
    self.lastSilentRankCallbackId = callbackId;
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.queryEnergyRanking\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"rankType\":\"energyRank\",\"periodType\":\"total\",\"version\":\"%@\",\"startNum\":1,\"startIndex\":0,\"pageSize\":200,\"contactsStatus\":\"N\",\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"%@\"}]",version,callbackId];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    if([self jsBridge]) {
        [self recordStage:@"请求全量好友排行榜（200位/页）"];
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
    }
}

//查询 20 个人是否有可领能量球
-(void)queryRobFlag:(NSString*)uids{
    [[AntForestManager sharedLock] lock];
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:16];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.fillUserRobFlag\",\"showError\":false,\"showLoading\":false,\"headers\":{\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"ags-source\":\"chInfo_ch_appcenter__chsub_9patch\"},\"requestData\":[{\"userIdList\":[%@],\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_%@.%@\"}]",uids,timeStamp,randNum];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    if([self jsBridge]) {
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
    }
    double robFlagDelay = 0.15 + (arc4random_uniform(100) / 1000.0);
    [NSThread sleepForTimeInterval:robFlagDelay];
    [[AntForestManager sharedLock] unlock];
}

// 查询已存在的账户名称
-(void)queryAccount:(NSString*)uids{
    NSString *timeStamp = [NSString stringWithFormat:@"%ld",(long)[[NSDate  date] timeIntervalSince1970]*1000];
    NSString *randNum=[AntForestManager getNumberRandom:16];
    NSString *arg1=[NSString stringWithFormat:@"[{\"handlerName\":\"APSocialNebulaPlugin.queryExistingAccounts\",\"data\":{\"uids\":[%@]},\"callbackId\":\"APSocialNebulaPlugin.queryExistingAccounts_%@.%@\"}]",uids,timeStamp,randNum];
    NSString *arg2 = @"https://render.alipay.com/p/yuyan/180020010001247580/home.html";
    if([self jsBridge]) {
        [self safeFlushBridge:[self jsBridge] message:arg1 url:arg2];
    }
}


-(NSMutableArray*)intArrToStr:(NSArray*)arr{
    // 将每个数字转换为带双引号的字符串
    NSMutableArray *quotedIds = [NSMutableArray array];
    for (NSNumber *number in arr) {
        NSString *quotedString = [NSString stringWithFormat:@"\"%@\"", number];  // 将数字加上双引号
        [quotedIds addObject:quotedString];
    }
    return quotedIds;
}

- (void)scanRankedFriends:(NSArray *)friendIds cycle:(NSUInteger)cycle {
    if (!friendIds.count || !self.enableAutoCollect || !self.jsBridge) {
        [self recordStage:@"诊断 · 排行榜无可扫描好友，转入找能量续查"];
        [self startTakeLookContinuation];
        return;
    }
    [self recordStage:[NSString stringWithFormat:@"诊断 · 排行榜好友扫描就绪（%lu 位），转入找能量续查", (unsigned long)friendIds.count]];
    // 剔除历史遗留的 50 轮 queryRobFlag/queryAccount 冗余请求轰炸，彻底释放 H5 容器并发槽位与 JSBridge 通道
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.enableAutoCollect && cycle == collectionCycle) {
            [self startTakeLookContinuation];
        }
    });
}


// 每隔300秒一次
-(void)autoCollectBubbles {
    [self autoCollectBubblesWithRush:NO];
}

-(void)autoCollectBubblesWithRush:(BOOL)isRush {
    @try {
        [self checkAndResetTodayEnergyIfNeeded];
        [self probeAndRestoreBridges];
        if (!self.enableAutoCollect || (!self.jsBridge && !self.oceanBridge)) {
            [self recordStage:[NSString stringWithFormat:@"诊断 · 收取未启动：自动收取=%d，森林桥接=%d，海洋桥接=%d", self.enableAutoCollect, self.jsBridge != nil, self.oceanBridge != nil]];
            return;
        }
        [self collectMaturedWaitingBubbles];
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (self.isScanRunning) {
            if (self.lastScanStartTime > 0 && now - self.lastScanStartTime > 30.0) {
                [self recordStage:@"诊断 · 检测到前一轮扫描超时挂起（>30s），自动解除死锁并重置状态"];
                self.isScanRunning = NO;
                takeLookRunning = NO;
                takeLookWaitingForFriend = NO;
                takeLookCurrentFriendId = nil;
                selfPriorityPending = NO;
            } else {
                [self recordStage:@"诊断 · 收取跳过：本轮扫描正在执行中"];
                return;
            }
        }
        if (self.lastPkInteractionTime > 0 && now - self.lastPkInteractionTime < kPkInteractionAvoidanceDuration) {
            [self recordStage:@"诊断 · 收取延后：用户正在浏览PK榜，5秒后自动重试"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (self.enableAutoCollect && !self.isScanRunning && self.jsBridge) {
                    [self autoCollectBubblesWithRush:isRush];
                }
            });
            return;
        }
        self.lastScanStartTime = now;
        self.isScanRunning = YES;
        
        NSDateFormatter *hourFmt = [[NSDateFormatter alloc] init];
        hourFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        hourFmt.dateFormat = @"HH:mm";
        NSString *currentHHmm = [hourFmt stringFromDate:[NSDate date]];
        NSInteger currentMinVal = currentHHmm.length >= 5 ? [[currentHHmm substringFromIndex:3] integerValue] : -1;
        BOOL isMorningRush = isRush || ([currentHHmm hasPrefix:@"07:"] && currentMinVal >= 0 && currentMinVal <= 35);

        oceanCleanedInCurrentRound = 0;
        oceanPlanLoggedThisRound = NO;
        oceanRunning = NO;
        oceanCurrentUserId = nil;
        oceanRequestToken++;
        lastCollectStartedAt = NSDate.date;
        collectionCycle++;
        self.lastRankFetchedIndex = 0;
        if (!sSerialRoutineRunning && !vitalityTaskRunning && !sVitalityRefreshPending) {
            sVitalityAutoRefreshRounds = 0;
        }
        initDailyTaskCache();
        @synchronized(self) {
            if (!sSerialRoutineRunning && !vitalityTaskRunning) {
                if (gVitalityTaskRetryCounts) [gVitalityTaskRetryCounts removeAllObjects];
                if (gFarmTaskRetryCounts) [gFarmTaskRetryCounts removeAllObjects];
            }
            for (NSString *key in [gDailyFailedTasks allObjects]) {
                if ([key.lowercaseString containsString:@"taobao"] || [key.lowercaseString containsString:@"tb_"]) {
                    [gDailyFailedTasks removeObject:key];
                }
            }
        }
        NSUInteger cycle = collectionCycle;
        selfPriorityPending = self.enableSelfCollect && (self.jsBridge != nil);
        selfPriorityCycle = cycle;
        [deferredFriendRankIds removeAllObjects];
        deferredRankedFriendIds = nil;
        @synchronized (self) {
            [pendingCollectBubbles removeAllObjects];
            if (!sDoubleCollectCheckedUsers) {
                sDoubleCollectCheckedUsers = [NSMutableSet set];
            } else {
                [sDoubleCollectCheckedUsers removeAllObjects];
            }
        }
        [shieldReportedFriendsInRound removeAllObjects];
        [self recordStage:isMorningRush ? @"⚡️ 早间黄金时段：全速全量扫描好友能量" : @"本轮扫描开始"];

        // 1. 发起全量好友排行榜查询（早间黄金时段绝对 0 延迟秒级触发！）
        static NSDate *lastRankFetchedDate = nil;
        BOOL isAppInBackground = ([UIApplication sharedApplication].applicationState != UIApplicationStateActive);
        BOOL hasCooldownPassed = (!lastRankFetchedDate || [[NSDate date] timeIntervalSinceDate:lastRankFetchedDate] > 120);
        BOOL isInteractingWithPk = (self.lastPkInteractionTime > 0 && (now - self.lastPkInteractionTime < 25.0));

        BOOL needsRankFetch = !isInteractingWithPk && (
                              isMorningRush || (self.friendsRank.count == 0) ||
                              (hasCooldownPassed && (isAppInBackground || (self.enableAutoRevive && isWithinReviveHours() && reviveDailyCount() < 6))));
        if (self.enableAutoCollect && needsRankFetch && self.jsBridge) {
            lastRankFetchedDate = [NSDate date];
            if (isMorningRush) {
                // 0ms 延迟，首位直接入队发出！
                [self queryTotalRank];
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    if (self.enableAutoCollect && cycle == collectionCycle && self.isScanRunning) {
                        [self queryTotalRank];
                    }
                });
            }
        }

        // 2. 发起本人首页能量查询
        if (self.enableSelfCollect && self.jsBridge) {
            dispatch_async(globalSerialQueueQuery, ^{
                [[AntForestManager sharedInstance] queryMyBubbles];
            });
        }

        // 3. 找能量续查调度
        if (self.jsBridge) {
            if (selfPriorityPending) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self releaseSelfPriorityForCycle:cycle reason:@"本人首页回包超时"];
                });
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(350 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    if (self.enableAutoCollect && cycle == collectionCycle && self.isScanRunning) {
                        [self startTakeLookContinuation];
                    }
                });
            }
        } else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (self.isScanRunning && cycle == collectionCycle) {
                    self.isScanRunning = NO;
                    takeLookRunning = NO;
                    [self recordStage:@"本轮海洋扫描完成"];
                }
            });
        }

        // 4. 日常任务严格串行编排（绝不并行撑爆手机运存；零点 00:00~00:30 与早间 07:00~07:30 绝对静默，100% 优先收能量）
        static NSTimeInterval sLastSerialRoutineCompletedAt = 0;
        static NSString *sLastRoutineActiveDay = nil;
        
        void (^scheduleSerialRoutineModules)(void) = ^{
            if (!self.enableAutoCollect) return;
            if (isEnergyPriorityQuietWindow()) {
                return;
            }
            if (!isWithinTaskActiveHours()) {
                return;
            }
            NSTimeInterval nowSec = [[NSDate date] timeIntervalSince1970];
            NSString *today = getCurrentDateString();
            BOOL isNewActiveDay = ![sLastRoutineActiveDay isEqualToString:today];
            // 长时间真后台看门狗：若串行调度锁超过 6 分钟未释放，强制自愈复位，彻底杜绝后台永久卡死
            if (sSerialRoutineRunning && (nowSec - sSerialRoutineStartedAt > 360.0)) {
                sSerialRoutineRunning = NO;
                sVitalityRefreshPending = NO;
            }
            if (sSerialRoutineRunning) return;
            if (!isNewActiveDay && (nowSec - sLastSerialRoutineCompletedAt < 900.0)) return;
            
            sSerialRoutineRunning = YES;
            sSerialRoutineStartedAt = nowSec;
            if (isNewActiveDay) {
                sLastRoutineActiveDay = today;
                [self recordStage:[NSString stringWithFormat:@"日常任务：%@活跃期开启，按顺序逐项串行调度（能量雨 → 打地鼠 → 光盘 → 蚂蚁庄园 → 领奖励 → 森林寻宝 → 新版保护地 → 神奇海洋 → AI摸鱼 → 神奇物种）...", getTaskActiveStartTimeString()]];
            }
            
            NSMutableArray<dispatch_block_t> *steps = [NSMutableArray array];
            if (self.enableAutoRain) {
                [steps addObject:^{
                    [self runBackgroundEnergyRainWithForce:YES];
                }];
            }
            if (self.enableAutoEarn) {
                [steps addObject:^{
                    [self runBackgroundWhackMoleWithForce:YES];
                }];
            }
            if (self.enableAutoEcoLife) {
                [steps addObject:^{
                    [self runBackgroundEcoLifeWithForce:YES];
                }];
            }
            // 蚂蚁庄园独立走专属 RPC（不占用 vitalityTaskQueue），提前调度确保真后台每次都能稳定触发喂食/雇佣/小课堂
            if (self.enableAutoManor) {
                [steps addObject:^{
                    [self checkAndRunManorAutomations];
                }];
                // 蚂蚁庄园装扮抽抽乐作为紧随其后的独立串行步骤：先日常池（含新解锁任务复刷），彻底结束后再 IP 池，绝不与其他模块交错
                [steps addObject:^{
                    [self runManorDrawMachineBackground];
                }];
            }
            if (self.enableAutoRewardTasks) {
                [steps addObject:^{
                    [self queryVitalityTaskListWithForce:YES];
                }];
                [steps addObject:^{
                    [self queryLotteryTaskListWithForce:YES];
                }];
                [steps addObject:^{
                    [self queryLeyuanTaskListWithForce:YES];
                }];
                // 领奖励与绿洲乐园跑完后补一次阶梯大奖终审，确保 12/12 解锁的 +40g / +60g / +100g 直接在首页自动领完
                [steps addObject:^{
                    [self queryVitalityTaskListWithForce:YES];
                    [self claimVitalityStageAwardsIfNeeded];
                }];
            }
            if (self.enableAutoPatrolNew) {
                [steps addObject:^{
                    [self queryMonopolyTaskListWithForce:YES];
                }];
            }
            if (self.enableCleanOcean) {
                [steps addObject:^{
                    [self cleanMyOceanThoroughly];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self queryOceanFriendList];
                    });
                }];
            }
            if (self.enableAutoOceanTasks) {
                [steps addObject:^{
                    [self queryOceanTaskListWithForce:YES];
                }];
            }
            if (self.enableAutoAIFish) {
                [steps addObject:^{
                    [self queryAIFishTaskListWithForce:YES];
                }];
            }
            if (self.enableAutoDodoTasks) {
                [steps addObject:^{
                    [self queryDodoTaskListWithForce:YES];
                }];
            }
            if (self.enableAutoFarmTasks) {
                [steps addObject:^{
                    [self queryFarmTaskListWithForce:YES];
                }];
            }
            
            if (!steps.count) {
                sSerialRoutineRunning = NO;
                return;
            }
            
            __block void (^runStepAtIndex)(NSUInteger);
            __block NSUInteger sWaitingStepIdx = NSNotFound;
            __block NSTimeInterval sWaitingStepSince = 0;
            __weak typeof(self) weakSelf = self;
            runStepAtIndex = ^(NSUInteger idx) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.enableAutoCollect || isEnergyPriorityQuietWindow() || idx >= steps.count) {
                    sSerialRoutineRunning = NO;
                    sLastSerialRoutineCompletedAt = [[NSDate date] timeIntervalSince1970];
                    runStepAtIndex = nil;
                    return;
                }
                // 若前一个模块仍在串行执行任务队列、装扮抽抽乐或等待 2.5s 自动刷新，最多等 90 秒后强制放行下一步，绝不无限死锁饿死后续模块
                if (vitalityTaskRunning || sVitalityRefreshPending || sManorDrawRunning) {
                    NSTimeInterval nowW = [[NSDate date] timeIntervalSince1970];
                    if (sWaitingStepIdx != idx) {
                        sWaitingStepIdx = idx;
                        sWaitingStepSince = nowW;
                    }
                    if (nowW - sWaitingStepSince < 90.0) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if (runStepAtIndex) runStepAtIndex(idx);
                        });
                        return;
                    }
                    sVitalityRefreshPending = NO;
                    sManorDrawRunning = NO;
                }
                sWaitingStepIdx = NSNotFound;
                sWaitingStepSince = 0;
                sVitalityAutoRefreshRounds = 0;
                sVitalityRefreshPending = NO;
                dispatch_block_t stepBlock = steps[idx];
                stepBlock();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (runStepAtIndex) runStepAtIndex(idx + 1);
                });
            };
            runStepAtIndex(0);
        };

        if (isEnergyPriorityQuietWindow()) {
            static NSTimeInterval sLastQuietWindowLog = 0;
            NSTimeInterval nowQuiet = [[NSDate date] timeIntervalSince1970];
            if (nowQuiet - sLastQuietWindowLog > 300.0) {
                sLastQuietWindowLog = nowQuiet;
                [self recordStage:@"⚡️ 能量成熟黄金时段（00:00~00:30 / 07:00~07:30）：日常任务完全静默，100% 优先收能量"];
            }
        } else {
            // 蚂蚁庄园持续状态监控：独立于日常串行任务锁，每次后台循环均检查饭盆余粮/喂食、小鸡外出召回、偷吃驱赶与被召回雇佣小鸡补雇
            if (self.enableAutoManor) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self runManorBackgroundMonitor];
                });
            }
            // 对齐 Sesame-GR：通过 fillUserRobFlag 批量补全全量好友的 canProtectBubble 复活状态
            if (self.enableAutoRevive && isWithinReviveHours() && reviveDailyCount() < 6) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self scanFriendsForReviveViaRobFlag];
                });
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                scheduleSerialRoutineModules();
            });
        }

        // 5. 本轮扫描安全看门狗（超时重置所有锁）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.isScanRunning && cycle == collectionCycle) {
                self.isScanRunning = NO;
                takeLookRunning = NO;
                takeLookWaitingForFriend = NO;
                takeLookCurrentFriendId = nil;
                selfPriorityPending = NO;
                [self recordStage:@"诊断 · 本轮扫描达到 35 秒安全超时释放锁"];
            }
        });
        self.failedTimes++;
        
    } @catch (NSException *exception) {
        // 捕获异常的代码
        //FileLog(@"Exception caught: %@", exception);
        [Tool Alert:[exception description]];
    }
}

// 每隔300秒一次
-(void)autoCollectBubblesV1 {
    @try {
        // 查询总排行 获取 AllFriendId MySelfUserId
        [[AntForestManager sharedInstance] queryTotalRank];
        
        // 延时 2 秒，遍历 AllFrinedID 每 20 个一组
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // 查询账户名称
            NSArray *allFriendId = [[[AntForestManager sharedInstance] friendsRank] allKeys];
            NSString *alluid = [[self intArrToStr:allFriendId] componentsJoinedByString:@","];
            [[AntForestManager sharedInstance] queryAccount:alluid];
            
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSInteger count = 0;
                NSInteger delay = 0;
                NSMutableArray *arrUid = [NSMutableArray array];  // 确保初始化 arrUid
                
                // 遍历所有好友 ID，每 20 个为一组
                for (NSNumber *userId in allFriendId) {
                    [arrUid addObject:userId];
                    count++;
                    FileLog(@"count:%ld userId:%@", (long)count, userId);
                    
                    // 每 20 个为一组，开始延时执行
                    if (count % 20 == 0) {
                        delay++;
                        FileLog(@"delay:%d", delay);
                        // 创建 arrUid 的副本，并延迟执行任务
                        NSMutableArray *groupArrUid = [arrUid mutableCopy];
                        // 延迟 3 秒执行每组的任务
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((delay - 1) * 3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if (arrUid.count > 0) {
                                NSString *uids = [[self intArrToStr:groupArrUid] componentsJoinedByString:@","];
                                FileLog(@"uids:%@", uids);
                                // 执行查询操作
                                [[AntForestManager sharedInstance] queryRobFlag:uids];
                            }
                        });
                        
                        // 清空 arrUid 数组
                        [arrUid removeAllObjects];
                    }
                }
                //最后一组
                if([arrUid count] > 0) {
                    delay++;
                    FileLog(@"last delay:%d", delay);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((delay - 1)* 3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSString *uids = [[self intArrToStr:arrUid] componentsJoinedByString:@","];
                        FileLog(@"最后一组uids:%@", uids);
                        // 执行查询操作
                        [[AntForestManager sharedInstance] queryRobFlag:uids];
                        [arrUid removeAllObjects];
                    });
                }
                
                
            });
        });
        
        // 主要是更新标题 失败次数与当前时间间隔
        self.failedTimes++;
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LogUpdated" object:nil];
    } @catch (NSException *exception) {
        // 捕获异常的代码
        FileLog(@"Exception caught: %@", exception);
        [Tool Alert:[exception description]];
    }
}


//自动收集能量每分钟执行一次
-(void)autoCollectBubblesOld{
    @try {
        [self takeLook];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self collectMaturedWaitingBubbles];
            self.failedTimes++;
            [[NSNotificationCenter defaultCenter] postNotificationName:@"LogUpdated" object:nil];
        });
    } @catch (NSException *exception) {
        FileLog(@"Exception caught: %@", exception);
        [Tool Alert:[exception description]];
    }
}

-(NSString*)getUserName:(NSString*)uid {
    @try {
        NSString *name = [self friendDisplayNameForUser:uid];
        return name ?: (uid ?: @"");
    } @catch (NSException *exception) {
        return uid ?: @"";
    }
}

- (void)addLog:(NSString *)logMessage {
    if (!logMessage.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self addLog:logMessage];
        });
        return;
    }
    
    NSString *cleanMessage = [logMessage stringByReplacingOccurrencesOfString:@"\n收取 · " withString:@"\n"];
    cleanMessage = [cleanMessage stringByReplacingOccurrencesOfString:@"\n收取 ·" withString:@"\n"];
    if ([cleanMessage hasPrefix:@"收取 · "]) {
        cleanMessage = [cleanMessage substringFromIndex:@"收取 · ".length];
    } else if ([cleanMessage hasPrefix:@"收取 ·"]) {
        cleanMessage = [cleanMessage substringFromIndex:@"收取 ·".length];
    }
    
    //日志持久化
    @try {
        // 保留足够的一轮扫描记录，面板仍只显示最近几条。
        NSMutableArray *arrLog = [[AntForestManager sharedInstance] logRecord];
        while(arrLog.count > 100) {
            [arrLog removeObjectAtIndex:0];
        }
        // 添加日志信息到数组中
        [arrLog addObject:cleanMessage];
        
        // 发送通知通知更新文本视图
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LogUpdated" object:nil];
        
        // 异步后台归档落盘，彻底移除主线程 synchronize 强行刷盘导致的 UI 卡顿死锁
        static dispatch_queue_t logSaveQueue = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            logSaveQueue = dispatch_queue_create("com.antforest.logsave", DISPATCH_QUEUE_SERIAL);
        });
        NSArray *copyLogs = [arrLog copy];
        dispatch_async(logSaveQueue, ^{
            @try {
                NSData *data = [NSKeyedArchiver archivedDataWithRootObject:copyLogs requiringSecureCoding:NO error:nil];
                if (data) {
                    [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"logRecord"];
                }
            } @catch (NSException *e) {}
        });
    }
    @catch (NSException *exception) {
        // 捕获异常的代码
        FileLog(@"Exception caught: %@", exception);
        [Tool Alert:[exception description]];
    }
}

- (void)recordCollectedEnergyFromResponse:(id)args {
    if (![args isKindOfClass:NSDictionary.class] && ![args isKindOfClass:NSArray.class]) return;
    NSDictionary *rootDict = [args isKindOfClass:NSDictionary.class] ? args : nil;
    NSString *opType = [NSString stringWithFormat:@"%@", rootDict[@"operationType"] ?: @""];
    NSString *handler = [NSString stringWithFormat:@"%@", rootDict[@"handlerName"] ?: @""];
    BOOL isCollectRPC = [opType containsString:@"collect"] || 
                        [opType containsString:@"settlement"] ||
                        [opType containsString:@"revive"] ||
                        [handler containsString:@"collect"] ||
                        [handler containsString:@"settlement"];
    if (rootDict && opType.length > 0 && !isCollectRPC) return;

    NSMutableArray *pending = [NSMutableArray arrayWithObject:args];
    while (pending.count) {
        id value = pending.lastObject; [pending removeLastObject];
        if ([value isKindOfClass:NSArray.class]) { [pending addObjectsFromArray:value]; continue; }
        if (![value isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *bubble = value;
        for (id child in bubble.allValues) if ([child isKindOfClass:NSDictionary.class] || [child isKindOfClass:NSArray.class]) [pending addObject:child];
        NSNumber *energy = bubble[@"collectedEnergy"];
        BOOL isAnimalEnergy = NO;
        if (!energy || energy.integerValue <= 0) {
            if (isCollectRPC && [bubble[@"energy"] respondsToSelector:@selector(integerValue)]) {
                NSInteger val = [bubble[@"energy"] integerValue];
                if (val > 0 && val <= 2000) {
                    energy = @(val);
                    isAnimalEnergy = YES;
                }
            }
        }
        if (!energy || energy.integerValue <= 0 || energy.integerValue > 2000) continue;
        if (!bubble[@"id"] && !isAnimalEnergy) continue;
        NSString *userId = [bubble[@"userId"] description] ?: (self.myUserId ?: @"");
        NSString *bubbleId = [bubble[@"id"] description] ?: (isAnimalEnergy ? [NSString stringWithFormat:@"SETTLE_%ld_%ld", (long)[[NSDate date] timeIntervalSince1970], (long)energy.integerValue] : @"");
        NSString *respId = [NSString stringWithFormat:@"%@", rootDict[@"responseId"] ?: (rootDict[@"callbackId"] ?: @"")];
        NSString *key = nil;
        if (respId.length > 0) {
            key = [NSString stringWithFormat:@"%@:%@:%@", respId, bubbleId, energy];
        } else {
            key = [NSString stringWithFormat:@"%@:%@:%ld", userId, bubbleId, (long)energy.integerValue];
        }
        if (bubbleId.length && [recordedCollectedBubbles containsObject:key]) continue;
        if (bubbleId.length) { if (recordedCollectedBubbles.count > 1000) [recordedCollectedBubbles removeAllObjects]; [recordedCollectedBubbles addObject:key]; }
        if (bubbleId.length) {
            @synchronized (self) {
                [pendingCollectBubbles removeObject:[NSString stringWithFormat:@"%@:%@", userId, bubbleId]];
            }
        }
        [self checkAndResetTodayEnergyIfNeeded];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        self.totalCollectedEnergy += energy.integerValue;
        self.todayCollectedEnergy += energy.integerValue;
        [defaults setInteger:self.totalCollectedEnergy forKey:@"totalCollectedEnergy"];
        [defaults setInteger:self.todayCollectedEnergy forKey:@"todayCollectedEnergy"];
        [defaults synchronize];
        BOOL isSelf = [userId isEqualToString:self.myUserId] || isAnimalEnergy;
        NSString *source = @"自己";
        if (isAnimalEnergy) {
            source = @"保护地巡护动物/能量雨";
        } else if (!isSelf) {
            NSDictionary *contact = [self.friendsName[userId] isKindOfClass:NSDictionary.class] ? self.friendsName[userId] : nil;
            NSString *name = [contact[@"displayName"] isKindOfClass:NSString.class] ? contact[@"displayName"] : nil;
            if (!name.length) name = [contact[@"name"] isKindOfClass:NSString.class] ? contact[@"name"] : nil;
            source = name.length ? [NSString stringWithFormat:@"好友\u201c%@\u201d", name] : @"好友";
        }
        NSString *message = isAnimalEnergy
            ? [NSString stringWithFormat:@"成功收取保护地/能量雨能量：%ld g（今日累计 %ld g）", (long)energy.integerValue, (long)self.todayCollectedEnergy]
            : (isSelf
                ? [NSString stringWithFormat:@"成功收取自己能量：%ld g（今日累计 %ld g）", (long)energy.integerValue, (long)self.todayCollectedEnergy]
                : [NSString stringWithFormat:@"成功收取%@的能量：%ld g（今日累计 %ld g）", source, (long)energy.integerValue, (long)self.todayCollectedEnergy]);
        [self recordStage:message];
        
        // 关键增强：适配“能量双击卡”！
        // 若成功收取好友能量，且当前好友在本轮中未执行过双击卡复查，立即在 350ms 后安排二次气泡复查，确保单轮内收满两次！
        if (!isSelf && userId.length > 0 && !isAnimalEnergy && self.isScanRunning && self.enableAutoCollect) {
            BOOL shouldRecheck = NO;
            @synchronized (self) {
                if (!sDoubleCollectCheckedUsers) sDoubleCollectCheckedUsers = [NSMutableSet set];
                if (![sDoubleCollectCheckedUsers containsObject:userId]) {
                    [sDoubleCollectCheckedUsers addObject:userId];
                    shouldRecheck = YES;
                }
            }
            if (shouldRecheck) {
                [self recordStage:[NSString stringWithFormat:@"诊断 · 检测到%@能量收取成功，启动能量双击卡复查...", source]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(350 * NSEC_PER_MSEC)), globalSerialQueueQuery, ^{
                    if (self.enableAutoCollect && self.isScanRunning) {
                        [[AntForestManager sharedInstance] queryFriendsBubbles:userId];
                    }
                });
            }
        }
    }
}

-(void)matchFriendIdAndBubbles:(id)args {
    @try {
        BOOL isTotalRankResponse = NO;
        if ([args isKindOfClass:NSDictionary.class]) {
            NSDictionary *dict = args;
            NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;
            NSString *respId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
            NSString *resultCode = [NSString stringWithFormat:@"%@", resData[@"resultCode"] ?: dict[@"resultCode"] ?: resData[@"resultStatus"] ?: dict[@"resultStatus"] ?: @""];
            NSString *memo = [NSString stringWithFormat:@"%@", resData[@"memo"] ?: dict[@"memo"] ?: resData[@"resultMsg"] ?: dict[@"resultMsg"] ?: resData[@"errorMessage"] ?: @""];
            if (([memo containsString:@"操作存在异常"] || [memo containsString:@"频繁"] || [resultCode isEqualToString:@"SECURITY_RISK"] || [resultCode isEqualToString:@"USER_OPERATE_LIMIT"]) && ![AntForestManager isManorResponse:args]) {
                static NSDate *lastForestRiskLogDate = nil;
                if (!lastForestRiskLogDate || [[NSDate date] timeIntervalSinceDate:lastForestRiskLogDate] > 300) {
                    lastForestRiskLogDate = [NSDate date];
                    [self recordStage:@"⚠️ 警告 · 服务端提示“近期操作存在异常”，已触发安全熔断暂停本轮扫描（保护账号安全）"];
                }
                self.isScanRunning = NO;
                return;
            }
            NSString *opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: (self.lastRpcOperationType ?: @""))];
            NSString *resDesc = [NSString stringWithFormat:@"%@", resData[@"resultDesc"] ?: dict[@"resultDesc"] ?: @""];
            BOOL isOceanSilentResp = [respId containsString:@"af_silent_ocean"];
            BOOL isOceanCleanOp = [dict[@"methodName"] isEqualToString:@"cleanFriendsOcean"] || [dict[@"operationType"] containsString:@"cleanFriendOcean"] || [dict[@"methodName"] isEqualToString:@"cleanOcean"] || [dict[@"operationType"] containsString:@"cleanOcean"] || [opType containsString:@"cleanFriendOcean"] || [opType containsString:@"cleanOcean"];
            BOOL isOceanCleanResp = isOceanSilentResp || isOceanCleanOp || resData[@"cleanRewardVOS"] || resData[@"canClearFriendSeaToday"];
            
            if (isOceanCleanResp && ([resultCode isEqualToString:@"LIMIT_EXCEEDED"] || [resultCode isEqualToString:@"ACCESS_DENIED"] || [resultCode isEqualToString:@"FORBIDDEN"] || [memo containsString:@"拒绝"] || [memo containsString:@"代理"] || [memo containsString:@"风控"])) {
                [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                [self recordStage:@"神奇海洋：收到服务端安全风险拦截，已自动熔断暂停本日清理（保护账号安全）"];
            }
            
            BOOL isOceanLimit = isOceanCleanResp && ([resultCode isEqualToString:@"CLEAN_TIMES_EXCEED"] || [resultCode isEqualToString:@"USER_CLEAN_TIRED"] || [resultCode isEqualToString:@"HELP_CLEAN_LIMIT"] || [resDesc containsString:@"已达20次"] || ([resDesc containsString:@"上限"] && [opType containsString:@"antocean"]));
            if (resData && isOceanCleanResp) {
                NSNumber *canClearToday = resData[@"canClearFriendSeaToday"];
                if ((canClearToday && [canClearToday boolValue] == NO) || isOceanLimit) {
                    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                    [self recordStage:@"神奇海洋：服务端确认今日海域清理已达上限（勤劳的你，明天见～）"];
                    [self oceanStopWithReason:nil];
                    return;
                }
                NSArray *rewards = resData[@"cleanRewardVOS"];
                NSString *cleanedUid = nil;
                if (oceanCurrentUserId.length > 0) {
                    cleanedUid = oceanCurrentUserId;
                } else if ([resData[@"cleanedUserId"] isKindOfClass:NSString.class] && [resData[@"cleanedUserId"] length] > 0) {
                    cleanedUid = resData[@"cleanedUserId"];
                } else if ([dict[@"cleanedUserId"] isKindOfClass:NSString.class] && [dict[@"cleanedUserId"] length] > 0) {
                    cleanedUid = dict[@"cleanedUserId"];
                } else if (self.lastCleanedOceanUserId.length > 0 && ![self.lastCleanedOceanUserId isEqualToString:self.myUserId]) {
                    cleanedUid = self.lastCleanedOceanUserId;
                } else if ([resData[@"userId"] isKindOfClass:NSString.class] && [resData[@"userId"] length] > 0) {
                    cleanedUid = resData[@"userId"];
                }
                self.lastCleanedOceanUserId = nil;
                BOOL isSelfOcean = (!cleanedUid.length || [cleanedUid isEqualToString:self.myUserId]);
                if (oceanCurrentUserId.length > 0 && ![oceanCurrentUserId isEqualToString:self.myUserId]) {
                    cleanedUid = oceanCurrentUserId;
                    isSelfOcean = NO;
                }
                if ([rewards isKindOfClass:NSArray.class] && rewards.count > 0) {
                    NSString *targetName = @"自己";
                    NSInteger currentCleanedCount = 0;
                    if (!isSelfOcean) {
                        NSString *displayName = [self waterDisplayNameForUser:cleanedUid];
                        targetName = displayName.length ? [NSString stringWithFormat:@"好友“%@”", displayName] : @"好友";
                        NSArray *cleanedArr = [[NSUserDefaults standardUserDefaults] arrayForKey:@"oceanCleanedFriendsToday"] ?: @[];
                        NSMutableSet *cleanedSet = [NSMutableSet setWithArray:cleanedArr];
                        if (cleanedUid.length) [cleanedSet addObject:cleanedUid];
                        currentCleanedCount = cleanedSet.count;
                        [[NSUserDefaults standardUserDefaults] setObject:cleanedSet.allObjects forKey:@"oceanCleanedFriendsToday"];
                        if (cleanedSet.count >= 20) {
                            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                            [self recordStage:[NSString stringWithFormat:@"神奇海洋：今日已帮满 20 位好友清理，已达每日上限"]];
                            [self oceanStopWithReason:nil];
                        }
                        oceanCleanedInCurrentRound++;
                    }
                    NSDictionary *first = rewards.firstObject;
                    NSString *name = first[@"name"] ?: @"垃圾";
                    NSArray *attach = [first[@"attachRewardBOList"] isKindOfClass:NSArray.class] ? first[@"attachRewardBOList"] : nil;
                    if (!isSelfOcean) {
                        if (attach.count > 0) {
                            [self recordStage:[NSString stringWithFormat:@"神奇海洋：获得%@的拼图碎片与%@（今日帮 %ld/20 位）", targetName, name, (long)currentCleanedCount]];
                        } else {
                            [self recordStage:[NSString stringWithFormat:@"神奇海洋：清理%@的%@（今日帮 %ld/20 位）", targetName, name, (long)currentCleanedCount]];
                        }
                    } else {
                        if (attach.count > 0) {
                            [self recordStage:[NSString stringWithFormat:@"神奇海洋：获得自己的拼图碎片与%@", name]];
                        } else {
                            [self recordStage:[NSString stringWithFormat:@"神奇海洋：清理自己的%@", name]];
                        }
                    }
                    if (isSelfOcean) {
                        myOceanCleanCount++;
                        if (myOceanCleanCount < 8) {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                                if (self.enableCleanOcean && (self.jsBridge || self.oceanBridge)) {
                                    [self cleanMyOcean];
                                }
                            });
                        }
                    } else {
                        oceanRunning = NO;
                        oceanCurrentUserId = nil;
                        oceanRequestToken++;
                        double delaySec = 2.5 + (arc4random_uniform(1500) / 1000.0);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if (self.enableCleanOcean) [self oceanSendNext];
                        });
                    }
                } else if (!isSelfOcean && (oceanRunning || isOceanCleanOp || isOceanSilentResp)) {
                    NSString *displayName = [self waterDisplayNameForUser:cleanedUid];
                    NSString *name = displayName.length ? [NSString stringWithFormat:@"好友“%@”", displayName] : @"好友";
                    NSString *failMsg = resData[@"resultDesc"] ?: resData[@"resultMsg"] ?: dict[@"resultDesc"] ?: dict[@"resultMsg"] ?: @"海域暂无可清理垃圾，尝试下一位";
                    if ([failMsg containsString:@"上限"] || [failMsg containsString:@"已达"] || [failMsg containsString:@"20次"] || [resultCode isEqualToString:@"CLEAN_TIMES_EXCEED"] || [resultCode isEqualToString:@"USER_CLEAN_TIRED"] || [resultCode isEqualToString:@"HELP_CLEAN_LIMIT"]) {
                        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                        [self recordStage:[NSString stringWithFormat:@"神奇海洋：服务端确认今日清理已达上限（%@）", failMsg]];
                        [self oceanStopWithReason:nil];
                    } else {
                        [self recordStage:[NSString stringWithFormat:@"神奇海洋：%@%@", name, failMsg]];
                        oceanRunning = NO;
                        oceanCurrentUserId = nil;
                        oceanRequestToken++;
                        double delaySec = 1.0 + (arc4random_uniform(800) / 1000.0);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if (self.enableCleanOcean) [self oceanSendNext];
                        });
                    }
                }
            }
            if (!resData && isOceanCleanResp && oceanRunning && oceanCurrentUserId.length > 0) {
                oceanRunning = NO;
                oceanCurrentUserId = nil;
                oceanRequestToken++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (self.enableCleanOcean) [self oceanSendNext];
                });
            }
            NSArray *list = nil;
            if ([resData isKindOfClass:NSDictionary.class]) {
                list = resData[@"friendList"] ?: resData[@"friendOceanList"] ?: resData[@"friendSeaList"] ?: resData[@"friendListVO"] ?: resData[@"friendInfoList"] ?: resData[@"friends"] ?: resData[@"oceanFriendList"] ?: resData[@"friendUserList"] ?: resData[@"oceanFriends"];
            }
            if (!list && [dict isKindOfClass:NSDictionary.class]) {
                list = dict[@"friendList"] ?: dict[@"friendOceanList"] ?: dict[@"friendSeaList"] ?: dict[@"friendListVO"] ?: dict[@"friendInfoList"] ?: dict[@"friends"] ?: dict[@"oceanFriendList"];
            }
            if (!opType.length) opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: (self.lastRpcOperationType ?: @""))];
            BOOL isOceanRespContext = isOceanSilentResp ||
                                      [opType containsString:@"antocean"] ||
                                      resData[@"canClearFriendSeaToday"] || resData[@"canCleanFriendSea"] ||
                                      resData[@"canClearFriendSea"] || resData[@"canClearSea"] ||
                                      resData[@"fillFlagVOList"] || dict[@"fillFlagVOList"] ||
                                      resData[@"allRankingList"] || dict[@"allRankingList"] ||
                                      resData[@"friendOceanList"] || resData[@"friendSeaList"] ||
                                      resData[@"oceanFriendList"] || resData[@"oceanFriends"] ||
                                      [dict[@"appName"] isEqualToString:@"antocean"] ||
                                      [dict[@"methodName"] isEqualToString:@"cleanFriendsOcean"] ||
                                      [dict[@"methodName"] isEqualToString:@"cleanOcean"];
            if (isOceanRespContext) {
                NSString *oceanErrDesc = [NSString stringWithFormat:@"%@ %@", resData[@"resultDesc"] ?: @"", dict[@"errorMessage"] ?: @""];
                if ([oceanErrDesc containsString:@"上限"]) {
                    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                    [self recordStage:[NSString stringWithFormat:@"神奇海洋：%@", resData[@"resultDesc"] ?: @"今日帮清理好友次数已达上限"]];
                    [self oceanStopWithReason:nil];
                } else if ([oceanErrDesc containsString:@"访问被拒绝"] || [oceanErrDesc containsString:@"代理"] || [oceanErrDesc containsString:@"VPN"] || [oceanErrDesc containsString:@"风控"] || [oceanErrDesc containsString:@"过于频繁"] || [dict[@"error"] integerValue] == 3000) {
                    sOceanRiskCooldownUntil = [[NSDate date] timeIntervalSince1970] + 7200.0;
                    [self oceanStopWithReason:@"神奇海洋触发频控保护，自动静默冷却 2 小时"];
                }
                
                // 对齐 Sesame-GR：解析 queryUserRanking / fillUserFlag 返回的 fillFlagVOList（仅收集 canClean == true 的好友）
                NSArray *fillFlags = [resData[@"fillFlagVOList"] isKindOfClass:NSArray.class] ? resData[@"fillFlagVOList"] : ([dict[@"fillFlagVOList"] isKindOfClass:NSArray.class] ? dict[@"fillFlagVOList"] : nil);
                if (fillFlags.count && ![[NSUserDefaults standardUserDefaults] boolForKey:@"oceanLimitReachedToday"]) {
                    NSMutableArray<NSString *> *cleanableFriends = [NSMutableArray array];
                    for (id f in fillFlags) {
                        if (![f isKindOfClass:NSDictionary.class]) continue;
                        if ([f[@"canClean"] boolValue]) {
                            NSString *uid = [AntForestManager extractUserIdFromDictionary:f];
                            if (uid.length && ![uid isEqualToString:self.myUserId]) {
                                [cleanableFriends addObject:uid];
                            }
                        }
                    }
                    if (cleanableFriends.count) {
                        [self scanOceanForFriends:cleanableFriends];
                    }
                }
                // 对齐 Sesame-GR：若 queryUserRanking 返回 allRankingList 超过 20 位，按每 20 位分批调 fillUserFlag 探测后续好友的 canClean 标记
                NSArray *allRank = [resData[@"allRankingList"] isKindOfClass:NSArray.class] ? resData[@"allRankingList"] : ([dict[@"allRankingList"] isKindOfClass:NSArray.class] ? dict[@"allRankingList"] : nil);
                if (allRank.count > 20 && ![[NSUserDefaults standardUserDefaults] boolForKey:@"oceanLimitReachedToday"]) {
                    NSMutableArray<NSString *> *extraIds = [NSMutableArray array];
                    for (NSUInteger i = 20; i < allRank.count && extraIds.count < 200; i++) {
                        id f = allRank[i];
                        if (![f isKindOfClass:NSDictionary.class]) continue;
                        NSString *uid = [AntForestManager extractUserIdFromDictionary:f];
                        if (uid.length && ![uid isEqualToString:self.myUserId]) {
                            [extraIds addObject:uid];
                        }
                    }
                    id bridge = self.oceanBridge ?: self.jsBridge;
                    if (bridge && extraIds.count) {
                        NSString *arg2 = (bridge == self.oceanBridge && self.oceanH5Url.length) ? self.oceanH5Url : ([self effectiveUrlForBridge:bridge] ?: @"https://render.alipay.com/p/yuyan/180020010001247580/home.html");
                        NSUInteger batchIndex = 0;
                        for (NSUInteger start = 0; start < extraIds.count; start += 20) {
                            NSRange r = NSMakeRange(start, MIN(20, extraIds.count - start));
                            NSArray<NSString *> *batch = [extraIds subarrayWithRange:r];
                            NSData *jsonData = [NSJSONSerialization dataWithJSONObject:batch options:0 error:nil];
                            if (!jsonData) continue;
                            NSString *batchJson = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
                            double delaySec = 1.2 + batchIndex * 1.5;
                            batchIndex++;
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                if (!self.enableCleanOcean || [[NSUserDefaults standardUserDefaults] boolForKey:@"oceanLimitReachedToday"]) return;
                                if ([[NSDate date] timeIntervalSince1970] < sOceanRiskCooldownUntil) return;
                                NSString *ts = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                                NSString *rn = [AntForestManager getNumberRandom:15];
                                NSString *argFill = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antocean.ocean.h5.fillUserFlag\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"ANT_FOREST\",\"uniqueId\":\"%@%@\",\"userIdList\":%@}],\"appName\":\"antocean\",\"getResponse\":true},\"callbackId\":\"rpc_af_silent_ocean_flag_%@.%@\"}]", ts, rn, batchJson, ts, rn];
                                [bridge _doFlushMessageQueue:argFill url:arg2];
                            });
                        }
                    }
                }
            }
            if (isOceanRespContext && [list isKindOfClass:NSArray.class] && list.count > 0) {
                NSNumber *canClearFriendSeaToday = resData[@"canClearFriendSeaToday"] ?: resData[@"canCleanFriendSea"] ?: resData[@"canClearFriendSea"] ?: resData[@"canClearSea"];
                NSInteger todayCleaned = [resData[@"todayCleanCount"] integerValue] ?: [resData[@"cleanedCount"] integerValue] ?: [resData[@"todayCleanedCount"] integerValue];
                if ((canClearFriendSeaToday && [canClearFriendSeaToday boolValue] == NO) || todayCleaned >= 20) {
                    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"oceanLimitReachedToday"];
                    [self recordStage:[NSString stringWithFormat:@"神奇海洋：服务端确认今日清理好友已达上限（%ld/20 位）", (long)MAX(20, todayCleaned)]];
                    [self oceanStopWithReason:nil];
                } else {
                    NSMutableArray<NSString *> *cleanableFriends = [NSMutableArray array];
                    for (id f in list) {
                        if ([f isKindOfClass:NSDictionary.class]) {
                            NSString *uid = [AntForestManager extractUserIdFromDictionary:f];
                            BOOL canClean = [f[@"seaCleanable"] boolValue] || [f[@"canClean"] boolValue] || ([f[@"rubbishNumber"] integerValue] > 0) || ([f[@"cleanStatus"] integerValue] == 1);
                            if (uid.length && (canClean || list.count <= 20)) [cleanableFriends addObject:uid];
                        } else if ([f isKindOfClass:NSString.class]) {
                            [cleanableFriends addObject:f];
                        }
                    }
                    if (cleanableFriends.count) {
                        [self scanOceanForFriends:cleanableFriends];
                    }
                }
            }
        }
        if ([args isKindOfClass:NSDictionary.class]) {
            NSDictionary *dict = args;
            NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;
            [self updateWaterFriendListFromResponse:args];
            if (waterRunning) {
                [self handleWaterResponse:args];
            }
            NSString *opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: (self.lastRpcOperationType ?: @""))];
            NSString *respId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
            BOOL isOurSilentRpc = [respId containsString:@"af_silent_"];
            BOOL isOurSilentRank = [respId containsString:@"af_silent_rank_"];
            
            BOOL isHomePagePayload = (resData[@"userEnergy"] != nil || dict[@"userEnergy"] != nil ||
                                      resData[@"combineHandlerVOMap"][@"userInfo"] != nil || dict[@"combineHandlerVOMap"][@"userInfo"] != nil ||
                                      resData[@"combineHandlerVOMap"][@"userBaseInfo"] != nil || dict[@"combineHandlerVOMap"][@"userBaseInfo"] != nil ||
                                      resData[@"bubbles"] != nil || dict[@"bubbles"] != nil ||
                                      resData[@"wateringBubbles"] != nil || dict[@"wateringBubbles"] != nil);

            BOOL isTaskListPayload = (resData[@"taskInfoList"] != nil || dict[@"taskInfoList"] != nil ||
                                      resData[@"taskList"] != nil || dict[@"taskList"] != nil ||
                                      resData[@"antOceanTaskVOList"] != nil || dict[@"antOceanTaskVOList"] != nil);

            NSString *periodType = resData[@"periodType"] ?: dict[@"periodType"];
            NSString *rankType = resData[@"rankType"] ?: dict[@"rankType"];
            BOOL isEnergyRankingOp = [opType containsString:@"queryEnergyRanking"] &&
                                     ![opType containsString:@"Challenge"] &&
                                     ![opType.lowercaseString containsString:@"pk"];

            // 1. 最高优先级保护：用户手动交互 PK 榜（青铜/白银/黄金/铂金/钻石/王者各段位）/排位赛/1v1能量挑战赛及下滑分页 fillUserRobFlag，必须优先识别并直接拦截返回！
            NSString *opTypeLower = [opType lowercaseString];
            NSArray *firstRankList = [resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] : ([dict[@"friendRanking"] isKindOfClass:NSArray.class] ? dict[@"friendRanking"] : nil);
            NSDictionary *firstRankItem = ([firstRankList.firstObject isKindOfClass:NSDictionary.class]) ? firstRankList.firstObject : nil;
            BOOL hasTotalDatas = (resData[@"totalDatas"] != nil || dict[@"totalDatas"] != nil);
            BOOL hasFirstItemPkFields = (firstRankItem[@"challengeExpectedSettlementResult"] != nil ||
                                         firstRankItem[@"challengeRankLevel"] != nil ||
                                         (!hasTotalDatas && firstRankItem && [firstRankItem[@"rank"] integerValue] < 0));
            BOOL isPkOrPvp = !isOurSilentRpc && !isHomePagePayload && !isTaskListPayload && (
                              isStrictPkOperationName(opType) ||
                              [opTypeLower containsString:@"pk"] ||
                              [opTypeLower containsString:@"pvp"] ||
                              [opTypeLower containsString:@"challenge"] ||
                              [opTypeLower containsString:@"arena"] ||
                              [opTypeLower containsString:@"filluserrobflag"] ||
                              hasFirstItemPkFields ||
                              resData[@"currentEnergyPvpBattleRecord"] != nil || dict[@"currentEnergyPvpBattleRecord"] != nil ||
                              resData[@"previousEnergyPvpBattleRecord"] != nil || dict[@"previousEnergyPvpBattleRecord"] != nil ||
                              resData[@"accumulativeWinProgress"] != nil || dict[@"accumulativeWinProgress"] != nil ||
                              resData[@"waitToReceiveRewardCount"] != nil || dict[@"waitToReceiveRewardCount"] != nil ||
                              resData[@"waitToReceiveRecordCount"] != nil || dict[@"waitToReceiveRecordCount"] != nil ||
                              resData[@"energyChallengeRank"] != nil || dict[@"energyChallengeRank"] != nil ||
                              resData[@"energyPvpInfo"] != nil || dict[@"energyPvpInfo"] != nil ||
                              resData[@"userPkInfo"] != nil || dict[@"userPkInfo"] != nil ||
                              resData[@"pkRanking"] != nil || dict[@"pkRanking"] != nil ||
                              resData[@"pkRankList"] != nil || dict[@"pkRankList"] != nil ||
                              resData[@"pkDatas"] != nil || dict[@"pkDatas"] != nil ||
                              resData[@"rankDisplayParamsVO"] != nil || dict[@"rankDisplayParamsVO"] != nil ||
                              resData[@"dynamicPromoteVO"] != nil || dict[@"dynamicPromoteVO"] != nil ||
                              resData[@"promoteLineEnergy"] != nil || dict[@"promoteLineEnergy"] != nil ||
                              resData[@"keepLineEnergy"] != nil || dict[@"keepLineEnergy"] != nil ||
                              resData[@"demoteLineEnergy"] != nil || dict[@"demoteLineEnergy"] != nil ||
                              resData[@"relegateLineEnergy"] != nil || dict[@"relegateLineEnergy"] != nil ||
                              resData[@"nextRankLevelName"] != nil || dict[@"nextRankLevelName"] != nil ||
                              resData[@"promoteCount"] != nil || dict[@"promoteCount"] != nil ||
                              resData[@"extendInfo"][@"rankHeadPortraitVOS"] != nil || dict[@"extendInfo"][@"rankHeadPortraitVOS"] != nil ||
                              resData[@"rankHeadPortraitVOS"] != nil || dict[@"rankHeadPortraitVOS"] != nil ||
                              resData[@"currentSeasonInfo"] != nil || dict[@"currentSeasonInfo"] != nil ||
                              resData[@"seasonInfo"] != nil || dict[@"seasonInfo"] != nil ||
                              resData[@"challengeRank"] != nil || dict[@"challengeRank"] != nil ||
                              resData[@"pkTaskList"] != nil || dict[@"pkTaskList"] != nil ||
                              resData[@"pkTasks"] != nil || dict[@"pkTasks"] != nil ||
                              (resData[@"myself"] && [resData[@"myself"][@"rank"] integerValue] > 0 && !resData[@"bubbles"] && !resData[@"wateringBubbles"] && !resData[@"userBaseInfo"]));

            BOOL isAIFishPayloadGuard = (resData[@"fishList"] != nil || dict[@"fishList"] != nil ||
                                         resData[@"graffitiExpireTime"] != nil || dict[@"graffitiExpireTime"] != nil ||
                                         resData[@"myFish"] != nil || dict[@"myFish"] != nil ||
                                         [opType containsString:@"antaifish"]);
            if (isAIFishPayloadGuard) {
                isPkOrPvp = NO;
            }
            // 在 PK 隔离拦截之前先提取两项安全数据（绝不污染 friendsRank 或 PK 视图）：
            // 1) 每日 1V1 能量挑战奖励检测与自动领取 (queryPvpHomeInfo / energyPvpInfo / receivedRewards)
            if (self.enableAutoRewardTasks && (resData[@"receivedRewards"] != nil || resData[@"currentEnergyPvpBattleRecord"] != nil || resData[@"previousEnergyPvpBattleRecord"] != nil || resData[@"energyPvpInfo"] != nil || resData[@"combineHandlerVOMap"][@"energyPvpInfo"] != nil || resData[@"waitToReceiveRewardCount"] != nil)) {
                [self handlePvpRewardResponse:resData];
            }
            // 2) fillUserRobFlag 回包中的 canProtectBubble 复活检测（即使 transformResponseData 剥离 responseId 也能精准命中）
            if (self.enableAutoRevive && isWithinReviveHours() && reviveDailyCount() < 6) {
                NSArray *robFlagRank = [resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] : nil;
                if (robFlagRank.count && !resData[@"pkRanking"] && !resData[@"pkDatas"] && !resData[@"energyChallengeRank"]) {
                    for (id rfObj in robFlagRank) {
                        if (![rfObj isKindOfClass:NSDictionary.class]) continue;
                        if (canReviveFriendBubble(rfObj)) {
                            NSString *rfUid = [AntForestManager extractUserIdFromDictionary:rfObj];
                            if (rfUid.length) [self queueAutoReviveForUser:rfUid];
                        }
                    }
                }
            }
            if (isPkOrPvp) {
                NSTimeInterval nowPk = [[NSDate date] timeIntervalSince1970];
                BOOL isOurBackgroundPvpOrRobFlag = (nowPk - sPvpRewardCheckPendingAt < 12.0 && (resData[@"currentEnergyPvpBattleRecord"] != nil || resData[@"energyPvpInfo"] != nil || resData[@"receivedRewards"] != nil || resData[@"waitToReceiveRewardCount"] != nil)) ||
                                                   (nowPk - sReviveRobFlagScanActiveAt < 20.0 && [opTypeLower containsString:@"filluserrobflag"]);
                if (!isOurBackgroundPvpOrRobFlag) {
                    self.lastPkInteractionTime = nowPk;
                    // 用户在前端 H5 手动交互 PK 榜/排位赛/挑战赛：
                    // 保持前端视图完全独立，绝不触发后台气泡匹配、任务刷新、签到、巡护等一切侧链逻辑，彻底杜绝死锁与卡顿！
                    [self recordStage:@"诊断 · 捕获PK/排位赛交互回包，保持前端视图独立，跳过自动化逻辑"];
                }
                return;
            }

            // 2. 严格识别真正的“总榜”（queryEnergyRanking + periodType=total，或包含纯净 totalDatas/friendRanking 的非PK榜单回包）：
            // 绝不包含任何 PK/排位/挑战/周榜 结构，既保证真机 transformResponseData 剥离 responseId 时也能自动复活(+5g)，又杜绝被非总榜覆盖
            BOOL hasPureRankData = (resData[@"totalDatas"] != nil || dict[@"totalDatas"] != nil || resData[@"friendRanking"] != nil || dict[@"friendRanking"] != nil);
            isTotalRankResponse = NO;
            if (isOurSilentRank || ((isEnergyRankingOp || hasPureRankData) && (!periodType.length || [periodType isEqualToString:@"total"]) && (!rankType.length || [rankType isEqualToString:@"energyRank"]))) {
                if (!isStrictPkOperationName(opType) &&
                    !hasFirstItemPkFields &&
                    !resData[@"energyChallengeRank"] && !dict[@"energyChallengeRank"] &&
                    !resData[@"energyPvpInfo"] && !dict[@"energyPvpInfo"] &&
                    !resData[@"userPkInfo"] && !dict[@"userPkInfo"] &&
                    !resData[@"pkRanking"] && !dict[@"pkRanking"] &&
                    !resData[@"challengeRank"] && !dict[@"challengeRank"] &&
                    !resData[@"rankDisplayParamsVO"] && !dict[@"rankDisplayParamsVO"] &&
                    !resData[@"dynamicPromoteVO"] && !dict[@"dynamicPromoteVO"] &&
                    !resData[@"promoteLineEnergy"] && !dict[@"promoteLineEnergy"] &&
                    !resData[@"keepLineEnergy"] && !dict[@"keepLineEnergy"] &&
                    !resData[@"demoteLineEnergy"] && !dict[@"demoteLineEnergy"] &&
                    !resData[@"relegateLineEnergy"] && !dict[@"relegateLineEnergy"] &&
                    !resData[@"nextRankLevelName"] && !dict[@"nextRankLevelName"] &&
                    !resData[@"promoteCount"] && !dict[@"promoteCount"] &&
                    !resData[@"extendInfo"][@"rankHeadPortraitVOS"] && !dict[@"extendInfo"][@"rankHeadPortraitVOS"] &&
                    !resData[@"rankHeadPortraitVOS"] && !dict[@"rankHeadPortraitVOS"]) {
                    isTotalRankResponse = YES;
                }
            }

            BOOL isReviveResp = [respId containsString:@"revive_"] ||
                                [opType containsString:@"protectBubble"] ||
                                [dict[@"handlerName"] isEqualToString:@"protectBubble"] ||
                                resData[@"protectBubble"] != nil ||
                                resData[@"userProtectResult"] != nil ||
                                (reviveRunning && (resData[@"vitalityAmount"] != nil ||
                                                   [waterResponseCode(resData) isEqualToString:@"TARGET_USER_PROTECT_BY_ENERGY_SHIELD"] ||
                                                   [waterResponseCode(resData) containsString:@"PROTECT"] ||
                                                   (!resData[@"bubbles"] && !resData[@"wateringBubbles"] && !resData[@"friendRanking"] && !resData[@"totalDatas"] &&
                                                    !resData[@"taskInfoList"] && !resData[@"antOceanTaskVOList"] && !resData[@"subFarmVO"] && !resData[@"farmVO"] &&
                                                    !resData[@"seaAreaVOs"] && !resData[@"moleInfo"] && !resData[@"difficultyInfo"] && !resData[@"waterLimit"] &&
                                                    !dict[@"contactsDicArray"] && (resData[@"resultCode"] != nil || resData[@"success"] != nil))));
            if (isReviveResp) {
                [self handleAutoReviveResponse:args];
            }
            BOOL isRainPayload = [respId containsString:@"rpc_rain_"] ||
                                 (sEnergyRainHomePending && (resData[@"canPlayToday"] != nil || resData[@"canGrantStatus"] != nil)) ||
                                 (sEnergyRainInProgress && resData[@"difficultyInfo"] != nil && resData[@"token"] != nil) ||
                                 (sEnergyRainSettlePending && !resData[@"bubbles"] && !resData[@"taskInfoList"] && !resData[@"friendRanking"] && !resData[@"moleInfo"] && !resData[@"difficultyInfo"] && (resData[@"resultCode"] != nil || resData[@"success"] != nil)) ||
                                 (sEnergyRainGrantListPending && resData[@"grantInfos"] != nil) ||
                                 (sEnergyRainGrantPending && !resData[@"bubbles"] && !resData[@"taskInfoList"] && !resData[@"friendRanking"]);
            if (isRainPayload) {
                [self handleEnergyRainRpcResponse:dict respId:respId];
            }
            BOOL isMolePayload = [respId containsString:@"rpc_mole_"] ||
                                 (sWhackMoleStartPending && (resData[@"moleInfo"] != nil || resData[@"canPlayMore"] != nil || [opType containsString:@"WhackMole"])) ||
                                 (sWhackMoleSettlePending && (resData[@"totalEnergy"] != nil || resData[@"canPlayMore"] != nil));
            if (isMolePayload) {
                [self handleWhackMoleRpcResponse:dict respId:respId];
            }
            NSDictionary *ecoInnerData = [resData[@"data"] isKindOfClass:NSDictionary.class] ? resData[@"data"] : nil;
            BOOL isEcoLifeUploadOrTickPending = (sEcoLifeUploadBeforePending || sEcoLifeUploadAfterPending || sEcoLifeDishTickPending);
            BOOL isEcoLifePayload = [respId containsString:@"rpc_ecolife_"] ||
                                    [opType containsString:@"alipay.ecolife.rpc.h5"] ||
                                    (ecoInnerData != nil && (ecoInnerData[@"actionListVO"] != nil ||
                                                             ecoInnerData[@"beforeMealsImageUrl"] != nil ||
                                                             ecoInnerData[@"afterMealsImageUrl"] != nil ||
                                                             (sEcoLifeOpenPending && ecoInnerData[@"opResult"] != nil) ||
                                                             (sEcoLifeDishQueryPending && ecoInnerData[@"status"] != nil) ||
                                                             (sEcoLifeDishTickPending && ecoInnerData[@"toastMsg"] != nil))) ||
                                    (isEcoLifeUploadOrTickPending && !resData[@"bubbles"] && !resData[@"taskInfoList"] && !resData[@"friendRanking"] && !resData[@"moleInfo"] && !resData[@"difficultyInfo"] && (resData[@"resultCode"] != nil || resData[@"success"] != nil));
            if (isEcoLifePayload) {
                [self handleEcoLifeRpcResponse:dict respId:respId];
            }
            BOOL isOceanQuizOrCombinePayload = [respId containsString:@"rpc_ocean_quiz_"] || [respId containsString:@"rpc_ocean_misc_"] || [respId containsString:@"rpc_ocean_seaarea_"] || [respId containsString:@"rpc_ocean_combine_"] || [respId containsString:@"rpc_ocean_extra_"] || [respId containsString:@"rpc_ocean_repair_"] ||
                                               (resData[@"questionId"] != nil && resData[@"options"] != nil) ||
                                               (sOceanQuizGetPending && ([[NSDate date] timeIntervalSince1970] - sOceanQuizGetPendingAt < 15.0) && resData[@"answered"] != nil) ||
                                               (sOceanQuizSubmitPending && (resData[@"correct"] != nil || resData[@"rightAnswer"] != nil || resData[@"answer"] != nil)) ||
                                               resData[@"bubbleVOList"] != nil ||
                                               resData[@"miscHandlerVOMap"] != nil ||
                                               resData[@"seaAreaVOs"] != nil ||
                                               resData[@"seaAreaExtraCollectVO"] != nil ||
                                               resData[@"fishDetailVO"] != nil ||
                                               resData[@"cleanRewardVOS"] != nil ||
                                               resData[@"surpriseRewardVOS"] != nil;
            if (isOceanQuizOrCombinePayload) {
                [self handleOceanQuizAndCombineResponse:dict respId:respId];
            }
            BOOL isGameCenterExtrasResp = [respId containsString:@"rpc_gc_extra_"] ||
                                          [opType containsString:@"gamecenter.queryHomePage"] ||
                                          [opType containsString:@"gamecenter.queryRecommendGames"] ||
                                          resData[@"taskModule"] != nil ||
                                          resData[@"todayRecommendVO"] != nil;
            if (isGameCenterExtrasResp) {
                [self handleGameCenterExtrasResponse:dict respId:respId];
            }
            NSArray *taskInfoList = [resData[@"taskInfoList"] isKindOfClass:NSArray.class] ? resData[@"taskInfoList"] : ([dict[@"taskInfoList"] isKindOfClass:NSArray.class] ? dict[@"taskInfoList"] : nil);
            if (resData[@"antOceanTaskVOList"] || [dict[@"antOceanTaskVOList"] isKindOfClass:NSArray.class] || [opType containsString:@"antocean.ocean.h5.queryTaskList"]) {
                [self handleOceanTaskListResponse:resData ?: dict];
            }
            NSString *signStr = [dict[@"data"] isKindOfClass:NSString.class] ? dict[@"data"] : ([resData[@"data"] isKindOfClass:NSString.class] ? resData[@"data"] : nil);
            BOOL isSignDateStr = (signStr.length >= 8 && signStr.length <= 15 && [signStr containsString:@"-"]);
            BOOL isSignResp = (([opType containsString:@"antiep.sign"] || [self.lastRpcOperationType containsString:@"antiep.sign"]) && isSignDateStr);
            BOOL isManualRankRpc = (!isOurSilentRpc && (resData[@"friendRanking"] != nil || resData[@"totalDatas"] != nil || dict[@"friendRanking"] != nil || dict[@"totalDatas"] != nil || isPkOrPvp));
            BOOL isForestBubbleOrRankResp = isHomePagePayload || hasPureRankData || resData[@"failedBubbleIds"] != nil || dict[@"failedBubbleIds"] != nil || resData[@"friendId"] != nil || dict[@"friendId"] != nil;
            if (![AntForestManager isManorResponse:args] && ![opType containsString:@"antocean"] && !isManualRankRpc && !isForestBubbleOrRankResp) {
                NSDictionary *dodoInnerData = [resData[@"data"] isKindOfClass:NSDictionary.class] ? resData[@"data"] : ([dict[@"data"] isKindOfClass:NSDictionary.class] ? dict[@"data"] : nil);
                id dodoTaskGroups = dodoInnerData[@"taskGroupInfoList"] ?: resData[@"taskGroupInfoList"] ?: dict[@"taskGroupInfoList"];
                BOOL isDodoHomeOrCollectResp = (dodoInnerData[@"animalBook"] != nil || dodoInnerData[@"limit"] != nil || dodoInnerData[@"animal"] != nil);
                if (dodoTaskGroups || isDodoHomeOrCollectResp || resData[@"forestTasksNew"] || resData[@"energySignVO"] || resData[@"forestSignVOList"] || dict[@"forestSignVOList"] || resData[@"forestSignVO"] || dict[@"forestSignVO"] || resData[@"signModel"] || dict[@"signModel"] || taskInfoList || resData[@"taskList"] || dict[@"taskList"] || resData[@"taskTriggerPlayInfo"] || dict[@"taskTriggerPlayInfo"] || resData[@"gameCenterDrawRights"] || dict[@"gameCenterDrawRights"] || resData[@"gameCenterDrawAwardList"] || dict[@"gameCenterDrawAwardList"] || resData[@"totalDiceCount"] != nil || dict[@"totalDiceCount"] != nil || resData[@"eventInfo"] || dict[@"eventInfo"] || resData[@"eventResult"] || dict[@"eventResult"] || resData[@"myFish"] || dict[@"myFish"] || resData[@"touchRewardList"] || dict[@"touchRewardList"] || resData[@"fishList"] || dict[@"fishList"] || resData[@"graffitiExpireTime"] || dict[@"graffitiExpireTime"] || resData[@"appraiseRewardRemainNum"] != nil || dict[@"appraiseRewardRemainNum"] != nil || resData[@"appraiseRewardList"] || dict[@"appraiseRewardList"] || resData[@"drawAsset"] || resData[@"drawEntranceVO"] || resData[@"drawActivity"] || resData[@"drawPrize"] || resData[@"drawPrizes"] || resData[@"times"] || resData[@"finishAwardResultVO"] || resData[@"receiveAwardResultVO"] || resData[@"awardResultVO"] || resData[@"finishVO"] || isSignResp || [opType containsString:@"antiep"] || [opType containsString:@"antdodo"] || [opType containsString:@"antisle.monopoly"] || [opType containsString:@"antaifish"] || [opType containsString:@"queryTaskList"] || [opType containsString:@"queryOptionalPlay"] || [opType containsString:@"queryGameList"] || [opType containsString:@"drawGameCenterAward"] || [opType containsString:@"queryCommonSign"] || [opType containsString:@"finishTask"] || [opType containsString:@"receiveTaskAward"] || [opType containsString:@"draw"] || [opType containsString:@"exchangeVitality"] || [opType containsString:@"exchangeTimesFromTask"] || [resData[@"code"] isEqualToString:@"400000040"] || [resData[@"code"] isEqualToString:@"400000004"] || [resData[@"code"] isEqualToString:@"400000030"] || [resData[@"code"] isEqualToString:@"B000000008"] || [resData[@"desc"] containsString:@"不支持rpc调用"] || [resData[@"desc"] containsString:@"无法领取"] || [dict[@"error"] integerValue] == 3000) {
                    [self handleVitalityTaskListResponse:dict];
                }
                BOOL isForestOp = [opType containsString:@"forest"] || [opType containsString:@"antmember.forest"] ||
                                  [opType containsString:@"antdodo"] || [opType containsString:@"antisle"] ||
                                  [opType containsString:@"antaifish"] || [opType containsString:@"antiepdraw"];
                BOOL isFarmOpOrBridge = [opType containsString:@"farm"] || [opType containsString:@"orchard"] || [opType containsString:@"baba"] ||
                                        (self.farmBridge && self.farmBridge != self.jsBridge);
                BOOL hasFarmExplicitData = resData[@"manureFactory"] || dict[@"manureFactory"] ||
                                           resData[@"balloonCooper"] || dict[@"balloonCooper"] ||
                                           resData[@"signTaskInfo"] || dict[@"signTaskInfo"] ||
                                           resData[@"helpFarmChannelConfig"] || dict[@"helpFarmChannelConfig"];
                if (self.enableAutoFarmTasks && !isForestOp && (isFarmOpOrBridge || hasFarmExplicitData)) {
                    [self handleFarmResponse:dict ?: resData];
                }
            } else if (self.enableAutoManor) {
                [self handleManorResponse:dict ?: resData];
            }
            
            // 自动识别本人ID（严格校验 NSDictionary 类型，避免能量雨等接口返回数字型 userEnergy 触发异常）
            NSDictionary *resUserBase = [resData[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"userBaseInfo"] : nil;
            NSDictionary *dictUserBase = [dict[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? dict[@"userBaseInfo"] : nil;
            NSDictionary *resUserEnergy = [resData[@"userEnergy"] isKindOfClass:NSDictionary.class] ? resData[@"userEnergy"] : nil;
            NSDictionary *dictUserEnergy = [dict[@"userEnergy"] isKindOfClass:NSDictionary.class] ? dict[@"userEnergy"] : nil;
            NSDictionary *resLoginBase = [resData[@"loginUserBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"loginUserBaseInfo"] : nil;
            NSDictionary *dictLoginBase = [dict[@"loginUserBaseInfo"] isKindOfClass:NSDictionary.class] ? dict[@"loginUserBaseInfo"] : nil;
            NSDictionary *resCombineUserBase = ([resData[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] && [resData[@"combineHandlerVOMap"][@"userInfo"] isKindOfClass:NSDictionary.class] && [resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] isKindOfClass:NSDictionary.class]) ? resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] : nil;
            NSDictionary *dictCombineUserBase = ([dict[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] && [dict[@"combineHandlerVOMap"][@"userInfo"] isKindOfClass:NSDictionary.class] && [dict[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] isKindOfClass:NSDictionary.class]) ? dict[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] : nil;
            NSString *curUid = resUserBase[@"userId"] ?: dictUserBase[@"userId"] ?: resUserEnergy[@"userId"] ?: dictUserEnergy[@"userId"] ?: resLoginBase[@"userId"] ?: dictLoginBase[@"userId"] ?: resCombineUserBase[@"userId"] ?: dictCombineUserBase[@"userId"];
            if ([curUid isKindOfClass:NSString.class] && curUid.length) {
                if (!self.myUserId.length) {
                    self.myUserId = curUid;
                    [self recordStage:@"本人账户已识别"];
                }
                [[NSUserDefaults standardUserDefaults] setObject:curUid forKey:@"lastKnownUserId"];
            }
            
            // 巡护动物能量球成功回包校验 (支持新版 collectMonopolyCreatureEnergy 与经典 collectAnimalRobEnergy)
            NSInteger collected = [resData[@"collectedEnergy"] integerValue];
            if (!collected && [dict[@"collectedEnergy"] respondsToSelector:@selector(integerValue)]) {
                collected = [dict[@"collectedEnergy"] integerValue];
            }
            NSString *resResultCode = [NSString stringWithFormat:@"%@", resData[@"resultCode"] ?: dict[@"resultCode"] ?: @""];
            NSString *resMemo = [NSString stringWithFormat:@"%@", resData[@"memo"] ?: dict[@"memo"] ?: resData[@"resultMsg"] ?: dict[@"resultMsg"] ?: @""];
            BOOL isAnimalRpc = !resData[@"bubbles"] && !dict[@"bubbles"] && !resData[@"userCreatureVO"] && !dict[@"userCreatureVO"] && (
                               [opType containsString:@"collectMonopolyCreatureEnergy"] || 
                               [opType containsString:@"collectAnimalRobEnergy"] ||
                               resData[@"creatureCode"] != nil ||
                               dict[@"creatureCode"] != nil);
                               
            if (isAnimalRpc) {
                NSString *respCode = resData[@"creatureCode"] ?: dict[@"creatureCode"];
                if (collected > 0) {
                    [self markAnimalEnergyCollectedTodayForCode:respCode name:@"" reason:@"收取成功回包"];
                    [self checkAndResetTodayEnergyIfNeeded];
                    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
                    self.totalCollectedEnergy += collected;
                    self.todayCollectedEnergy += collected;
                    [defaults setInteger:self.totalCollectedEnergy forKey:@"totalCollectedEnergy"];
                    [defaults setInteger:self.todayCollectedEnergy forKey:@"todayCollectedEnergy"];
                    [defaults synchronize];
                    [self recordStage:[NSString stringWithFormat:@"收取 · 保护地巡护动物能量球已成功收取：%ldg（今日累计 %ldg）", (long)collected, (long)self.todayCollectedEnergy]];
                } else if ([resResultCode isEqualToString:@"ENERGY_CAN_NOT_COLLECT"] || 
                           [resResultCode isEqualToString:@"ENERGY_HAS_COLLECTED"] || 
                           [resResultCode isEqualToString:@"ENERGY_NOT_EXIST"] ||
                           [resMemo containsString:@"已收"] ||
                           [resMemo containsString:@"不可收"] ||
                           [resMemo containsString:@"不存在"]) {
                    [self markAnimalEnergyCollectedTodayForCode:respCode name:@"" reason:resMemo.length ? resMemo : resResultCode];
                }
            }
            
            // 自动检测森林伙伴/巡护动物 (userCreatureVO，来自 queryUsingCreatureInfo 或 queryHomePage)
            NSDictionary *creatureVO = resData[@"userCreatureVO"] ?: dict[@"userCreatureVO"];
            if ([creatureVO isKindOfClass:NSDictionary.class]) {
                NSString *cCode = creatureVO[@"creatureCode"] ?: @"hongshandongwuyuan#dani";
                NSString *cName = creatureVO[@"displayInfo"][@"creatureNameText"] ?: @"大鲵";
                NSDictionary *robVO = [creatureVO[@"robEnergyVO"] isKindOfClass:NSDictionary.class] ? creatureVO[@"robEnergyVO"] : nil;
                NSInteger yesterdayEnergy = [robVO[@"yesterdayRobEnergy"] integerValue];
                NSString *yesterdayShortDay = [robVO[@"yesterdayShortDay"] isKindOfClass:NSString.class] ? robVO[@"yesterdayShortDay"] : @"";
                BOOL energyIsCollect = [robVO[@"energyIsCollect"] boolValue] || [robVO[@"isCollect"] boolValue] || [robVO[@"isCollected"] boolValue];
                
                NSInteger cEnergy = yesterdayEnergy ?: ([creatureVO[@"levelRobEnergy"] integerValue] ?: [creatureVO[@"initialRobEnergy"] integerValue]);
                if (cEnergy <= 0) cEnergy = 30;
                
                if (energyIsCollect || [self isAnimalEnergyCollectedTodayForCode:cCode name:cName]) {
                    // 今日已收，立即锁定防重
                    [self markAnimalEnergyCollectedTodayForCode:cCode name:cName reason:@"伙伴信息标记今日已收"];
                } else if (yesterdayEnergy > 0) {
                    [self recordStage:[NSString stringWithFormat:@"保护地巡护：探测到%@头顶巡护能量（%ldg），正在通过官方专有接口收取...", cName, (long)yesterdayEnergy]];
                    [self collectMonopolyCreatureEnergyWithCode:cCode shortDay:yesterdayShortDay energy:yesterdayEnergy name:cName];
                } else {
                    [self receiveAnimalEnergyWithPropId:cCode propType:cCode animalId:cCode energy:cEnergy name:cName isCollected:NO];
                }
            }
        }
        [self recordCollectedEnergyFromResponse:args];
        if (!self.enableAutoCollect) return;
        if (args != nil && [args isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = args;
            NSDictionary *resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;
            NSString *respId = [NSString stringWithFormat:@"%@", dict[@"responseId"] ?: (dict[@"callbackId"] ?: @"")];
            NSString *opType = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: (self.lastRpcOperationType ?: @""))];
            NSArray *firstRankList = [resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] : ([dict[@"friendRanking"] isKindOfClass:NSArray.class] ? dict[@"friendRanking"] : nil);
            NSDictionary *firstRankItem = ([firstRankList.firstObject isKindOfClass:NSDictionary.class]) ? firstRankList.firstObject : nil;
            // 匹配 每日能量签到 (forestSignVOList 或 forestSignVO 或 signModel)
            NSArray *signList = [resData[@"forestSignVOList"] isKindOfClass:NSArray.class] ? resData[@"forestSignVOList"] : ([dict[@"forestSignVOList"] isKindOfClass:NSArray.class] ? dict[@"forestSignVOList"] : nil);
            if (!signList.count && [resData[@"forestSignVO"] isKindOfClass:NSDictionary.class]) {
                signList = @[resData[@"forestSignVO"]];
            } else if (!signList.count && [dict[@"forestSignVO"] isKindOfClass:NSDictionary.class]) {
                signList = @[dict[@"forestSignVO"]];
            }
            if(signList.count) {
                for(NSDictionary *sign in signList) {
                    if (![sign isKindOfClass:NSDictionary.class]) continue;
                    NSString *signId = [sign objectForKey:@"signId"];
                    NSString *sceneCode = [sign objectForKey:@"sceneCode"] ?: @"ANTFOREST_ENERGY_TASK_SIGN";
                    NSString *currSignKey = [sign objectForKey:@"currentSignKey"] ?: getCurrentDateString();
                    NSArray *signRecords = [sign objectForKey:@"signRecords"];
                    for(NSDictionary *record in signRecords){
                        if (![record isKindOfClass:NSDictionary.class]) continue;
                        NSString *signKey = [record objectForKey:@"signKey"];
                        BOOL isSigned = [record[@"signed"] boolValue];
                        if(([signKey isEqualToString:currSignKey] || [signKey isEqualToString:getCurrentDateString()]) && !isSigned){
                            if(signId.length){
                                static NSTimeInterval sLastSignAttemptTime = 0;
                                NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                                @synchronized(self) {
                                    if ([gDailyCompletedTasks containsObject:@"SIGN_TODAY"]) {
                                        [gDailyCompletedTasks removeObject:@"SIGN_TODAY"];
                                        saveDailyTaskCache();
                                    }
                                    if (now - sLastSignAttemptTime > 10.0) {
                                        sLastSignAttemptTime = now;
                                        [self recordStage:@"领奖励：检测到每日能量签到，正在执行签到..."];
                                        [self signVitalityTask:signId sceneCode:sceneCode];
                                    }
                                }
                            }
                        } else if (([signKey isEqualToString:currSignKey] || [signKey isEqualToString:getCurrentDateString()]) && isSigned) {
                            @synchronized(self) {
                                if (![gDailyCompletedTasks containsObject:@"SIGN_TODAY"]) {
                                    [gDailyCompletedTasks addObject:@"SIGN_TODAY"];
                                    saveDailyTaskCache();
                                }
                            }
                        }
                    }
                }
            }
            
            // 检测 combineHandlerVOMap 中的 energyContinuousSign (来自 queryHomePage，停留在森林首页无需打开抽屉即可感知签到状态)
            NSDictionary *combineVOMap = [resData[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] ? resData[@"combineHandlerVOMap"] : ([dict[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] ? dict[@"combineHandlerVOMap"] : nil);
            NSDictionary *contSignVO = [combineVOMap[@"energyContinuousSign"] isKindOfClass:NSDictionary.class] ? combineVOMap[@"energyContinuousSign"] : nil;
            NSDictionary *daysVO = [contSignVO[@"continuousSignDaysVO"] isKindOfClass:NSDictionary.class] ? contSignVO[@"continuousSignDaysVO"] : nil;
            if (daysVO) {
                BOOL isSigned = [daysVO[@"signed"] boolValue];
                if (!isSigned) {
                    @synchronized(self) {
                        if ([gDailyCompletedTasks containsObject:@"SIGN_TODAY"]) {
                            [gDailyCompletedTasks removeObject:@"SIGN_TODAY"];
                            saveDailyTaskCache();
                        }
                    }
                    if (self.enableAutoRewardTasks) {
                        static NSTimeInterval sLastContSignAttemptTime = 0;
                        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                        if (now - sLastContSignAttemptTime > 5.0) {
                            sLastContSignAttemptTime = now;
                            [self recordStage:@"领奖励：检测到今日尚未签到（首页状态），优先触发签到与任务列表拉取..."];
                            [self queryVitalityTaskListWithForce:YES];
                        }
                    }
                }
            }
            
            // 匹配 takelook 返回的 friendID（仅当插件正在执行后台找能量扫描时才由插件接管并查气泡，避免干扰用户手动找能量跳转）
            NSString *takeLookFriendId = [resData[@"friendId"] isKindOfClass:NSString.class] ? resData[@"friendId"] : ([dict[@"friendId"] isKindOfClass:NSString.class] ? dict[@"friendId"] : nil);
            if(takeLookRunning && takeLookFriendId.length) {
                NSString *friendId = takeLookFriendId;
                if (![self consumeTakeLookFriend:friendId]) return;
                //继续查这个人的能量球
                dispatch_async(globalSerialQueueQuery, ^{
                    [[AntForestManager sharedInstance] queryFriendsBubbles:friendId];
                });
            }
            // 匹配查询好的返回的所有能量球（兼容 userBaseInfo、userEnergy、loginUserBaseInfo 与 combineHandlerVOMap，排除 collectEnergy 结算回包）
            id bubblesList = dict[@"bubbles"] ?: resData[@"bubbles"];
            id wateringBubblesList = dict[@"wateringBubbles"] ?: resData[@"wateringBubbles"];
            NSDictionary *dictUserBase = [dict[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? dict[@"userBaseInfo"] : nil;
            NSDictionary *resUserBase = [resData[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"userBaseInfo"] : nil;
            NSDictionary *dictLoginBase = [dict[@"loginUserBaseInfo"] isKindOfClass:NSDictionary.class] ? dict[@"loginUserBaseInfo"] : nil;
            NSDictionary *resLoginBase = [resData[@"loginUserBaseInfo"] isKindOfClass:NSDictionary.class] ? resData[@"loginUserBaseInfo"] : nil;
            NSDictionary *dictUserEnergy = [dict[@"userEnergy"] isKindOfClass:NSDictionary.class] ? dict[@"userEnergy"] : nil;
            NSDictionary *resUserEnergy = [resData[@"userEnergy"] isKindOfClass:NSDictionary.class] ? resData[@"userEnergy"] : nil;
            NSDictionary *dictCombineUserBase = ([dict[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] && [dict[@"combineHandlerVOMap"][@"userInfo"] isKindOfClass:NSDictionary.class] && [dict[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] isKindOfClass:NSDictionary.class]) ? dict[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] : nil;
            NSDictionary *resCombineUserBase = ([resData[@"combineHandlerVOMap"] isKindOfClass:NSDictionary.class] && [resData[@"combineHandlerVOMap"][@"userInfo"] isKindOfClass:NSDictionary.class] && [resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] isKindOfClass:NSDictionary.class]) ? resData[@"combineHandlerVOMap"][@"userInfo"][@"userBaseInfo"] : nil;
            id userInfoMap = dictUserBase ?: resUserBase ?: dictLoginBase ?: resLoginBase ?: dictUserEnergy ?: resUserEnergy ?: dictCombineUserBase ?: resCombineUserBase;
            NSString *explicitBubbleOp = [NSString stringWithFormat:@"%@", dict[@"operationType"] ?: (resData[@"operationType"] ?: @"")];
            BOOL isCollectBubbleResp = [respId containsString:@"af_silent_collect_"] ||
                                       [explicitBubbleOp containsString:@"collectEnergy"] ||
                                       resData[@"failedBubbleIds"] != nil || dict[@"failedBubbleIds"] != nil ||
                                       resData[@"robExpandOverLimitToday"] != nil || dict[@"robExpandOverLimitToday"] != nil ||
                                       ([bubblesList isKindOfClass:NSArray.class] && [(NSArray *)bubblesList count] > 0 &&
                                        [[(NSArray *)bubblesList firstObject] isKindOfClass:NSDictionary.class] &&
                                        [(NSArray *)bubblesList firstObject][@"collectedEnergy"] != nil &&
                                        [(NSArray *)bubblesList firstObject][@"collectStatus"] == nil);
            
            if(!isCollectBubbleResp && (bubblesList || wateringBubblesList) && userInfoMap) {
                // 1. 提取登录账户 UID (loginUserBaseInfo 恒等于当前登录用户)
                NSString *loginUid = dict[@"loginUserBaseInfo"][@"userId"] ?: resData[@"loginUserBaseInfo"][@"userId"];
                if (loginUid.length) {
                    if (!self.myUserId.length || ![self.myUserId isEqualToString:loginUid]) {
                        self.myUserId = loginUid;
                        [self recordStage:@"本人账户已识别"];
                        [[NSUserDefaults standardUserDefaults] setObject:loginUid forKey:@"lastKnownUserId"];
                    }
                }
                
                // 2. 提取当前气泡所属页面用户的 UID (好友页为好友 UID，本人首页为本人 UID)
                NSString *userId = nil;
                if (dictUserBase) {
                    userId = [dictUserBase objectForKey:@"userId"];
                } else if (resUserBase) {
                    userId = [resUserBase objectForKey:@"userId"];
                } else if (dictUserEnergy) {
                    userId = [dictUserEnergy objectForKey:@"userId"];
                } else if (resUserEnergy) {
                    userId = [resUserEnergy objectForKey:@"userId"];
                } else if (resCombineUserBase[@"userId"]) {
                    userId = resCombineUserBase[@"userId"];
                } else if (dictCombineUserBase[@"userId"]) {
                    userId = dictCombineUserBase[@"userId"];
                }
                
                if (![userId isKindOfClass:NSString.class] || !userId.length) {
                    userId = loginUid ?: self.myUserId;
                }
                if (!userId.length) {
                    [self recordStage:@"诊断 · 气泡回包跳过：账户尚未识别"];
                    return;
                }
                
                NSString *dName = dictUserEnergy[@"displayName"] ?: resUserEnergy[@"displayName"] ?: dictUserBase[@"displayName"] ?: resUserBase[@"displayName"];
                if (userId.length && [dName isKindOfClass:NSString.class] && dName.length && !self.friendsName[userId]) {
                    self.friendsName[userId] = dName;
                }
                
                // 3. 严格判定是否为本人首页：
                // 如果回包为好友页面（包含 nextAction=="Friend"，或者 userBaseInfo/userEnergy 且不等于本人 UID），则绝非本人首页
                BOOL isFriendPage = [resData[@"nextAction"] isEqualToString:@"Friend"] || 
                                    [dict[@"nextAction"] isEqualToString:@"Friend"] ||
                                    (dictUserBase[@"userId"] && self.myUserId.length && ![dictUserBase[@"userId"] isEqualToString:self.myUserId]) ||
                                    (resUserBase[@"userId"] && self.myUserId.length && ![resUserBase[@"userId"] isEqualToString:self.myUserId]) ||
                                    (dictUserEnergy[@"userId"] && self.myUserId.length && ![dictUserEnergy[@"userId"] isEqualToString:self.myUserId]) ||
                                    (resUserEnergy[@"userId"] && self.myUserId.length && ![resUserEnergy[@"userId"] isEqualToString:self.myUserId]);
                
                BOOL mine = !isFriendPage && (
                    (userId.length && self.myUserId.length && [userId isEqualToString:self.myUserId]) ||
                    (!dictUserBase && !dictUserEnergy && !resUserBase && !resUserEnergy)
                );
                
                if (self.enableAutoRevive && !mine && userId.length) {
                    NSDictionary *userInfo = [dict[@"userBaseInfo"] isKindOfClass:NSDictionary.class] ? dict[@"userBaseInfo"] : nil;
                    NSDictionary *userEnergy = [dict[@"userEnergy"] isKindOfClass:NSDictionary.class] ? dict[@"userEnergy"] : nil;
                    NSDictionary *userForest = [dict[@"userForest"] isKindOfClass:NSDictionary.class] ? dict[@"userForest"] : nil;
                    if (canReviveFriendBubble(dict) || canReviveFriendBubble(resData) || canReviveFriendBubble(userInfo) || canReviveFriendBubble(userEnergy) || canReviveFriendBubble(userForest)) {
                        [self queueAutoReviveForUser:userId];
                    }
                }
                
                //判断是否有能量保护罩
                if (!mine) {
                    NSArray *pArr = [dict objectForKey:@"usingUserProps"] ?: [dict objectForKey:@"usingUserPropsNew"];
                    if (pArr) {
                        for (NSDictionary *dic in pArr) {
                            NSString *type = [dic objectForKey:@"type"] ?: [dic objectForKey:@"propGroup"] ?: @"";
                            if ([type containsString:@"Shield"] || [type containsString:@"shield"]) {
                                [self recordStage:@"诊断 · 好友气泡回包：检测到保护罩，跳过该好友"];
                                if (userId.length) {
                                    long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
                                    long long endMs = [dic[@"endTime"] respondsToSelector:@selector(longLongValue)] ? [dic[@"endTime"] longLongValue] : 0;
                                    if (endMs <= nowMs || endMs - nowMs > 86400000LL) {
                                        endMs = nowMs + 1800000LL;
                                    }
                                    @synchronized (self) {
                                        if (!sShieldedFriendsExpireMs) {
                                            sShieldedFriendsExpireMs = [NSMutableDictionary dictionary];
                                        }
                                        sShieldedFriendsExpireMs[userId] = @(endMs);
                                    }
                                }
                                static dispatch_once_t onceToken;
                                dispatch_once(&onceToken, ^{
                                    if (!shieldReportedFriendsInRound) {
                                        shieldReportedFriendsInRound = [NSMutableSet set];
                                    }
                                });
                                if (userId.length && ![shieldReportedFriendsInRound containsObject:userId]) {
                                    [shieldReportedFriendsInRound addObject:userId];
                                    NSString *friendName = nil;
                                    id fInfo = userId.length ? self.friendsName[userId] : nil;
                                    if ([fInfo isKindOfClass:NSString.class] && [(NSString *)fInfo length] > 0) {
                                        friendName = (NSString *)fInfo;
                                    } else if ([fInfo isKindOfClass:NSDictionary.class]) {
                                        friendName = [AntForestManager extractNameFromDictionary:fInfo];
                                    }
                                    if (!friendName.length) {
                                        friendName = dictUserEnergy[@"displayName"] ?: dictUserBase[@"displayName"];
                                    }
                                    if (!friendName.length) {
                                        friendName = @"好友";
                                    }
                                    [self recordStage:[NSString stringWithFormat:@"好友“%@”开启了能量保护罩，已跳过", friendName]];
                                }
                                [self advanceTakeLookForFriend:userId];
                                return;
                            }
                        }
                    }
                }
                
                NSMutableDictionary *dictBubbles = [dict objectForKey:@"bubbles"] ?: [resData objectForKey:@"bubbles"];
                NSUInteger available = 0, waiting = 0;
                for (NSDictionary *bubble in dictBubbles) {
                    if ([[bubble objectForKey:@"collectStatus"] isEqualToString:@"AVAILABLE"]) available++;
                    if ([[bubble objectForKey:@"collectStatus"] isEqualToString:@"WAITING"]) waiting++;
                }
                
                if (mine) {
                    // 经典道具形态的动物巡护 (usingUserPropsNew / usingUserProps)
                    NSArray *props = dict[@"usingUserPropsNew"] ?: dict[@"usingUserProps"] ?: dict[@"loginUserUsingPropNew"];
                    if ([props isKindOfClass:NSArray.class]) {
                        for (NSDictionary *prop in props) {
                            NSString *pGroup = [NSString stringWithFormat:@"%@", prop[@"propGroup"] ?: @""];
                            NSString *pType = [NSString stringWithFormat:@"%@", prop[@"propType"] ?: @""];
                            if ([pGroup isEqualToString:@"animal"] || [pType containsString:@"ANIMAL"] || [pType containsString:@"HANLI"] || [pType containsString:@"dani"] || [pType containsString:@"animal"]) {
                                NSString *propId = prop[@"propId"];
                                NSDictionary *extInfo = nil;
                                if ([prop[@"extInfo"] isKindOfClass:NSString.class]) {
                                    NSData *d = [prop[@"extInfo"] dataUsingEncoding:NSUTF8StringEncoding];
                                    if (d) extInfo = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                                } else if ([prop[@"extInfo"] isKindOfClass:NSDictionary.class]) {
                                    extInfo = prop[@"extInfo"];
                                }
                                NSDictionary *animalDict = [extInfo[@"animal"] isKindOfClass:NSDictionary.class] ? extInfo[@"animal"] : nil;
                                NSString *animalId = animalDict[@"animalId"] ?: extInfo[@"animalId"] ?: @"";
                                NSString *animalName = animalDict[@"name"] ?: extInfo[@"name"] ?: prop[@"propName"] ?: @"巡护伙伴";
                                
                                // 全面检查已收状态
                                BOOL isCollected = [extInfo[@"isCollected"] boolValue] || 
                                                   [extInfo[@"collected"] boolValue] || 
                                                   [extInfo[@"hasCollected"] boolValue] || 
                                                   [animalDict[@"isCollected"] boolValue] ||
                                                   [animalDict[@"collected"] boolValue] ||
                                                   [animalDict[@"hasCollected"] boolValue] ||
                                                   [extInfo[@"status"] isEqualToString:@"COLLECTED"] ||
                                                   [extInfo[@"collectStatus"] isEqualToString:@"COLLECTED"] ||
                                                   [prop[@"status"] isEqualToString:@"COLLECTED"] ||
                                                   [prop[@"collectStatus"] isEqualToString:@"COLLECTED"] ||
                                                   ([extInfo[@"canCollect"] respondsToSelector:@selector(boolValue)] && ![extInfo[@"canCollect"] boolValue]);
                                
                                // 检查待收能量字段
                                NSNumber *uncollectedNum = extInfo[@"uncollectedEnergy"] ?: animalDict[@"uncollectedEnergy"];
                                if (uncollectedNum != nil && [uncollectedNum integerValue] == 0) {
                                    isCollected = YES;
                                }
                                
                                NSString *targetCode = animalId.length ? animalId : pType;
                                if (isCollected || [self isAnimalEnergyCollectedTodayForCode:targetCode name:animalName]) {
                                    [self markAnimalEnergyCollectedTodayForCode:targetCode name:animalName reason:@"首页道具标记已收取"];
                                    continue;
                                }
                                
                                NSInteger energy = [extInfo[@"energy"] integerValue];
                                if (energy <= 0) energy = [extInfo[@"leftEnergy"] integerValue];
                                if (energy <= 0 && uncollectedNum != nil) energy = [uncollectedNum integerValue];
                                if (energy <= 0) energy = [animalDict[@"energy"] integerValue];
                                
                                // 仅当未收过且无显式 0 能量时，才以能力容量兜底
                                if (energy <= 0) {
                                    NSInteger capacity = [extInfo[@"robEnergyInRound"] integerValue] ?: [animalDict[@"robAbility"][@"robEnergyInRound"] integerValue];
                                    if (capacity > 0) energy = capacity;
                                }
                                
                                [self receiveAnimalEnergyWithPropId:propId propType:pType animalId:animalId energy:energy name:animalName isCollected:NO];
                            }
                        }
                    }
                    // 独立气泡形态的动物巡护 (wateringBubbles / bubbles 中的 animal/creature)
                    NSArray *wbList = dict[@"wateringBubbles"] ?: resData[@"wateringBubbles"];
                    if ([wbList isKindOfClass:NSArray.class]) {
                        for (NSDictionary *wb in wbList) {
                            if (![wb isKindOfClass:NSDictionary.class]) continue;
                            NSString *bizType = [NSString stringWithFormat:@"%@", wb[@"bizType"] ?: @""];
                            NSString *bId = [NSString stringWithFormat:@"%@", wb[@"id"] ?: wb[@"bubbleId"] ?: @""];
                            if ([bizType containsString:@"animal"] || [bizType containsString:@"creature"] || [bId containsString:@"dani"] || [bId containsString:@"hongshan"]) {
                                if ([self isAnimalEnergyCollectedTodayForCode:@"hongshandongwuyuan#dani" name:@"大鲵"]) {
                                    continue;
                                }
                                NSInteger wEnergy = [wb[@"fullEnergy"] integerValue] ?: [wb[@"energy"] integerValue];
                                [self receiveAnimalEnergyWithPropId:bId propType:@"hongshandongwuyuan#dani" animalId:@"hongshandongwuyuan#dani" energy:wEnergy name:@"大鲵" isCollected:NO];
                            }
                        }
                    }
                }
                [self recordStage:[NSString stringWithFormat:@"诊断 · %@气泡回包：总 %lu 个，可收 %lu 个，等待 %lu 个", mine ? @"本人" : @"好友", (unsigned long)dictBubbles.count, (unsigned long)available, (unsigned long)waiting]];
                if (mine && !self.enableSelfCollect) {
                    [self recordStage:@"已跳过本人能量"];
                    [self releaseSelfPriorityForCycle:collectionCycle reason:@"本人收取已关闭"];
                    return;
                }
                // 初始化一个空的可变数组
                NSMutableArray *bidArr = [NSMutableArray array];
                BOOL waitingBubblesUpdated = NO;
                for (NSDictionary *bubble in dictBubbles) {
                    if (![bubble isKindOfClass:NSDictionary.class]) continue;
                    id rawBUserId = [bubble objectForKey:@"userId"];
                    NSString *bUserId = ([rawBUserId isKindOfClass:NSString.class] && [(NSString *)rawBUserId length] > 0) ? (NSString *)rawBUserId : ([rawBUserId respondsToSelector:@selector(stringValue)] ? [rawBUserId stringValue] : nil);
                    if (!bUserId.length) {
                        bUserId = [userId isKindOfClass:NSString.class] ? userId : ([userId respondsToSelector:@selector(stringValue)] ? [(id)userId stringValue] : @"");
                    }
                    id rawBid = [bubble objectForKey:@"id"];
                    NSString *bid = [rawBid isKindOfClass:NSString.class] ? (NSString *)rawBid : ([rawBid respondsToSelector:@selector(stringValue)] ? [rawBid stringValue] : nil);
                    id overTime = [bubble objectForKey:@"overTime"];
                    id remainEnergy = [bubble objectForKey:@"remainEnergy"];
                    
                    //可收取直接收取
                    if([[bubble objectForKey:@"collectStatus"] isEqualToString:@"AVAILABLE"] && bUserId.length && bid.length){
                        [bidArr addObject:bid];
                        NSString *friendName = [self friendDisplayNameForUser:bUserId];
                        NSString *targetDesc = [bUserId isEqualToString:self.myUserId] ? @"自己" : [NSString stringWithFormat:@"好友“%@”", friendName];
                        [self recordStage:[NSString stringWithFormat:@"收取%@的能量球（%@g）", targetDesc, remainEnergy]];
                        dispatch_async(globalSerialQueueCollect, ^{
                            [[AntForestManager sharedInstance] collectBubbles:bUserId bubblesId:bid];
                        });
                        
                    }
                    if([[bubble objectForKey:@"collectStatus"] isEqualToString:@"INSUFFICIENT"]){
                        // 能量不足只记录调试日志，避免在主日志面板中刷屏
                        NSLog(@"[AntForestPort] 能量不足: %@, 剩%@g, %@", [self friendDisplayNameForUser:bUserId], remainEnergy, bid);
                    }
                    //等待中放入字典树中（支持单好友多颗等待能量球累加存储，到点毫秒级蹲守秒收）
                    if([[bubble objectForKey:@"collectStatus"] isEqualToString:@"WAITING"] && [overTime respondsToSelector:@selector(longLongValue)] && [overTime longLongValue] > 0 && bUserId.length && bid.length){
                        NSMutableDictionary* fb = [[AntForestManager sharedInstance] friendsBubbles];
                        @synchronized (self) {
                            NSDictionary *existing = [fb[bUserId] isKindOfClass:NSDictionary.class] ? fb[bUserId] : nil;
                            NSMutableDictionary *userBubbles = existing ? [existing mutableCopy] : [NSMutableDictionary dictionary];
                            userBubbles[bid] = @([overTime longLongValue]);
                            [fb setObject:userBubbles forKey:bUserId];
                            waitingBubblesUpdated = YES;
                        }
                        // 等待能量球入库只进系统日志，避免每颗气泡挤爆用户面板
                        NSLog(@"[AntForestPort] 等待能量球入库: %@, %@g, %@", [self friendDisplayNameForUser:bUserId], remainEnergy, bid);
                    }
                    //可帮助直接帮助
                    if([[bubble objectForKey:@"canHelpCollect"] isEqualToNumber:@1]){
                        NSString *friendName = [self friendDisplayNameForUser:bUserId];
                        NSString *targetDesc = [bUserId isEqualToString:self.myUserId] ? @"自己" : [NSString stringWithFormat:@"好友“%@”", friendName];
                        [self recordStage:[NSString stringWithFormat:@"帮助%@收取能量球（%@g）", targetDesc, remainEnergy]];
                    }
                }
                if (waitingBubblesUpdated) {
                    NSDictionary *fbSnapshot = nil;
                    @synchronized (self) {
                        fbSnapshot = [self.friendsBubbles copy];
                    }
                    if (fbSnapshot) {
                        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                            NSData *data = [NSKeyedArchiver archivedDataWithRootObject:fbSnapshot requiringSecureCoding:NO error:nil];
                            if (data) {
                                [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"friendsBubbles"];
                            }
                        });
                    }
                }
                
                // 匹配 wateringBubbles（包含好友浇水赠能、保护地巡护动物每日巡护能量球）
                NSArray *wateringBubbles = dict[@"wateringBubbles"] ?: resData[@"wateringBubbles"];
                if ([wateringBubbles isKindOfClass:NSArray.class]) {
                    static NSMutableSet *collectedWateringBids = nil;
                    static dispatch_once_t wbOnce;
                    dispatch_once(&wbOnce, ^{
                        collectedWateringBids = [NSMutableSet set];
                    });
                    
                    for (NSDictionary *wb in wateringBubbles) {
                        if (![wb isKindOfClass:NSDictionary.class]) continue;
                        id bidNum = wb[@"id"] ?: wb[@"bubbleId"];
                        if ([bidNum respondsToSelector:@selector(longLongValue)] && [bidNum longLongValue] > 0) {
                            NSString *bid = [bidNum isKindOfClass:NSString.class] ? (NSString *)bidNum : ([bidNum respondsToSelector:@selector(stringValue)] ? [bidNum stringValue] : [NSString stringWithFormat:@"%@", bidNum]);
                            NSString *bizType = [NSString stringWithFormat:@"%@", wb[@"bizType"] ?: @""];
                            NSString *fullEnergy = [NSString stringWithFormat:@"%@", wb[@"fullEnergy"] ?: wb[@"energy"] ?: @""];
                            
                            // 严防误收与刷屏：
                            // 1) 本人首页复活金球 (fuhuo) 需走专属接口 alipay.antforest.forest.h5.collectRebornEnergy（对齐 Sesame-GR）
                            // 2) 本人首页好友复活回赠金球 (baohuhuizeng) 需带 bizType="baohuhuizeng" 收取
                            // 3) 好友首页若 fuhuo 气泡 extInfo.restTimes == 0，立即同步服务端今日复活上限
                            if (!mine && [bizType isEqualToString:@"fuhuo"]) {
                                NSDictionary *wbExt = [wb[@"extInfo"] isKindOfClass:NSDictionary.class] ? wb[@"extInfo"] : nil;
                                if (wbExt && wbExt[@"restTimes"] != nil && [wbExt[@"restTimes"] integerValue] == 0) {
                                    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"autoReviveLimitReachedToday"];
                                    [NSUserDefaults.standardUserDefaults setInteger:6 forKey:@"autoReviveCount"];
                                    [NSUserDefaults.standardUserDefaults synchronize];
                                }
                            }
                            if (mine && [bizType isEqualToString:@"fuhuo"]) {
                                if ([collectedWateringBids containsObject:bid]) continue;
                                [collectedWateringBids addObject:bid];
                                [self recordStage:[NSString stringWithFormat:@"发现本人复活金球（%@g），正在自动收取...", fullEnergy]];
                                PSDJsBridge *b = self.jsBridge;
                                if (b) {
                                    NSString *tsR = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                                    NSString *argReborn = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antforest.forest.h5.collectRebornEnergy\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"source\":\"chInfo_ch_appcenter__chsub_9patch\"}],\"getResponse\":true},\"callbackId\":\"rpc_reborn_%@.%@\"}]", tsR, [AntForestManager getNumberRandom:12]];
                                    [self safeFlushBridge:b message:argReborn url:@"https://render.alipay.com/p/yuyan/180020010001247580/home.html"];
                                }
                            } else if (mine && [bizType isEqualToString:@"baohuhuizeng"]) {
                                if ([collectedWateringBids containsObject:bid]) continue;
                                [collectedWateringBids addObject:bid];
                                NSString *targetUid = self.myUserId.length ? self.myUserId : userId;
                                [self recordStage:[NSString stringWithFormat:@"发现好友复活回赠金球（%@g），正在自动收取...", fullEnergy]];
                                PSDJsBridge *b = self.jsBridge;
                                if (b && targetUid.length) {
                                    NSString *tsH = [NSString stringWithFormat:@"%ld", (long)([[NSDate date] timeIntervalSince1970] * 1000)];
                                    NSString *argHuizeng = [NSString stringWithFormat:@"[{\"handlerName\":\"rpc\",\"data\":{\"operationType\":\"alipay.antmember.forest.h5.collectEnergy\",\"showError\":false,\"showLoading\":false,\"requestData\":[{\"bizType\":\"baohuhuizeng\",\"bubbleIds\":[%@],\"source\":\"chInfo_ch_appcenter__chsub_9patch\",\"userId\":\"%@\",\"version\":\"20241025\"}],\"getResponse\":true},\"callbackId\":\"rpc_huizeng_%@.%@\"}]", bid, targetUid, tsH, [AntForestManager getNumberRandom:12]];
                                    [self safeFlushBridge:b message:argHuizeng url:@"https://render.alipay.com/p/yuyan/180020010001247580/home.html"];
                                }
                            } else if (mine || [bizType containsString:@"animal"] || [wb[@"canHelpCollect"] isEqualToNumber:@1]) {
                                if ([collectedWateringBids containsObject:bid]) {
                                    continue;
                                }
                                if (collectedWateringBids.count > 500) {
                                    [collectedWateringBids removeAllObjects];
                                }
                                [collectedWateringBids addObject:bid];
                                
                                NSString *targetUid = (mine || [bizType containsString:@"animal"]) ? (self.myUserId.length ? self.myUserId : userId) : (userId ?: self.myUserId);
                                [self recordStage:[NSString stringWithFormat:@"发现赠能/巡护能量（%@g，ID：%@）并自动收取", fullEnergy, bid]];
                                dispatch_async(globalSerialQueueCollect, ^{
                                    [[AntForestManager sharedInstance] collectBubbles:targetUid bubblesId:bid];
                                });
                            }
                        }
                    }
                }
                
                if (mine && selfPriorityPending) {
                    // 这个串行队列中的屏障排在本人的 collect 请求之后，好友请求只能在此后入队。
                    NSUInteger cycle = selfPriorityCycle;
                    dispatch_async(globalSerialQueueCollect, ^{
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self releaseSelfPriorityForCycle:cycle reason:@"本人收取请求已提交"];
                        });
                    });
                }
                [self advanceTakeLookForFriend:userId];
                //                //一键收取 能量球多时 提示不合法
                //                if([bidArr count] > 0 && userId) {
                //                    NSString* bidStr = [bidArr componentsJoinedByString:@","];
                //                    NSString *log = [NSString stringWithFormat:@"%@\n一键收取能量球, %@",[[AntForestManager sharedInstance] getUserName:userId],bidStr];
                //                    [[AntForestManager sharedInstance] addLog:log];
                //                    [[AntForestManager sharedInstance] collectBubbles:userId bubblesId:bidStr];
                //                }
            } else if (takeLookRunning && [respId containsString:@"af_silent_friend_"]) {
                [self advanceTakeLookForFriend:takeLookCurrentFriendId];
            }
            // 匹配用户名与头像（合并保留全昵称与头像URL，避免覆盖丢字段，并实时通知好友选择页刷新）
            if([dict objectForKey:@"contactsDicArray"]) {
                NSArray *cArr = [dict objectForKey:@"contactsDicArray"];
                for(NSDictionary *cdict in cArr) {
                    NSString *userId = [AntForestManager extractUserIdFromDictionary:cdict];
                    if (userId.length) [self mergeContactInfo:cdict forUserId:userId];
                }
                NSDictionary *fnSnap = nil;
                @synchronized(self) { fnSnap = [self.friendsName copy]; }
                NSData *data = [NSKeyedArchiver archivedDataWithRootObject:fnSnap requiringSecureCoding:NO error:nil];
                if (data) {
                    [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"friendsName"];
                    [[NSUserDefaults standardUserDefaults] synchronize];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"WaterFriendListUpdated" object:nil];
                });
            }
            // 先查询本人首页；严格的“本人收取完成后再查好友”由独立修复处理。
            if (!resData) resData = [dict[@"resData"] isKindOfClass:NSDictionary.class] ? dict[@"resData"] : nil;
            if(resData && resData[@"myself"]) {
                NSDictionary *myDict = resData[@"myself"];
                NSString *userIdMy = [AntForestManager extractUserIdFromDictionary:myDict] ?: [myDict objectForKey:@"userId"];
                BOOL hadUserIdBefore = (self.myUserId.length > 0);
                if (userIdMy.length) {
                    if (!hadUserIdBefore) {
                        [[AntForestManager sharedInstance] setMyUserId:userIdMy];
                        [self recordStage:@"收取 · 本人账户已识别"];
                        // 首次识别本人账户时，若开启本人收集且本轮扫描执行中，初次补查一次
                        if (self.isScanRunning) {
                            if (self.enableSelfCollect) {
                                dispatch_async(globalSerialQueueQuery, ^{
                                    [[AntForestManager sharedInstance] queryMyBubbles];
                                });
                            }
                            if (self.enableAutoRewardTasks) {
                                dispatch_async(globalSerialQueueQuery, ^{
                                    [[AntForestManager sharedInstance] queryVitalityTaskList];
                                });
                            }
                        }
                    } else {
                        [[AntForestManager sharedInstance] setMyUserId:userIdMy];
                    }
                }
                NSNumber *canCollectEnergy = [myDict objectForKey:@"canCollectEnergy"];
                [self recordStage:[NSString stringWithFormat:@"诊断 · 本人能量状态：%@", [canCollectEnergy isEqualToNumber:@1] ? @"可收" : @"暂无成熟能量"]];
            }
            // 严格隔离榜单类型：仅允许真正的“总榜”（queryEnergyRanking + periodType=total）进入好友总榜缓存与自动收取扫描
            // 彻底杜绝 PK榜/排位赛/挑战榜/周榜 污染总榜并引发循环分页与卡死
            if(isTotalRankResponse && (resData[@"totalDatas"] || dict[@"totalDatas"] || resData[@"friendRanking"] || dict[@"friendRanking"])) {
                NSArray *rankArr = ([resData[@"totalDatas"] isKindOfClass:NSArray.class] && [resData[@"totalDatas"] count] > 0) ? resData[@"totalDatas"] :
                                   (([dict[@"totalDatas"] isKindOfClass:NSArray.class] && [dict[@"totalDatas"] count] > 0) ? dict[@"totalDatas"] :
                                   ([resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] :
                                   ([dict[@"friendRanking"] isKindOfClass:NSArray.class] ? dict[@"friendRanking"] : nil)));
                NSUInteger collectable = 0;
                NSUInteger revivable = 0;
                for (NSDictionary *dictRank in rankArr) {
                    if ([[dictRank objectForKey:@"canCollectEnergy"] isEqualToNumber:@1]) collectable++;
                    if (canReviveFriendBubble(dictRank)) revivable++;
                }
                [self recordStage:[NSString stringWithFormat:@"诊断 · 排行榜校验回包：%lu 位，可收 %lu 位，待复活 %lu 位", (unsigned long)rankArr.count, (unsigned long)collectable, (unsigned long)revivable]];
                if (revivable > 0) {
                    [self recordStage:[NSString stringWithFormat:@"复活 · 排行榜扫描发现 %lu 位好友有待复活过期能量(+5g)", (unsigned long)revivable]];
                }
                if (self.enableAutoRevive) {
                    for(NSDictionary *dictRank in rankArr) {
                        NSString *userId = [AntForestManager extractUserIdFromDictionary:dictRank];
                        if (!userId.length) continue;
                        [self mergeContactInfo:dictRank forUserId:userId];
                        if (canReviveFriendBubble(dictRank)) {
                            [self queueAutoReviveForUser:userId];
                        }
                    }
                }
                if (self.isScanRunning) {
                    long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
                    for(NSDictionary *dictRank in rankArr) {
                        NSString *userId = [AntForestManager extractUserIdFromDictionary:dictRank];
                        if (!userId.length) continue;
                        BOOL isShielded = NO;
                        @synchronized (self) {
                            long long shieldExp = [sShieldedFriendsExpireMs[userId] longLongValue];
                            if (shieldExp > nowMs) isShielded = YES;
                        }
                        BOOL isCollectable = !isShielded && [[dictRank objectForKey:@"canCollectEnergy"] isEqualToNumber:@1];
                        BOOL isReviveable = canReviveFriendBubble(dictRank);
                        long long laterTimeMs = (!isShielded && [dictRank[@"canCollectLaterTime"] respondsToSelector:@selector(longLongValue)]) ? [dictRank[@"canCollectLaterTime"] longLongValue] : -1;
                        BOOL isMaturingSoon = NO;
                        if (laterTimeMs > 0) {
                            if (laterTimeMs <= nowMs) {
                                isCollectable = YES;
                            } else if (laterTimeMs - nowMs <= 1800000) {
                                @synchronized (self) {
                                    NSDictionary *cached = [self.friendsBubbles[userId] isKindOfClass:NSDictionary.class] ? self.friendsBubbles[userId] : nil;
                                    if (!cached.count) isMaturingSoon = YES;
                                }
                            }
                        }
                        if (isCollectable || isReviveable || isMaturingSoon){
                            self.lastScanStartTime = [[NSDate date] timeIntervalSince1970];
                            if (selfPriorityPending) {
                                if (![deferredFriendRankIds containsObject:userId]) {
                                    [deferredFriendRankIds addObject:userId];
                                }
                            } else {
                                dispatch_async(globalSerialQueueQuery, ^{
                                    [[AntForestManager sharedInstance] queryFriendsBubbles:userId];
                                });
                            }
                        }
                    }
                }
            }
            //匹配排行（仅在确认是总榜回包时更新 friendsRank 与分页，绝不覆盖其他榜单）
            NSArray *rankTotalArr = isTotalRankResponse ? (([resData[@"totalDatas"] isKindOfClass:NSArray.class] && [resData[@"totalDatas"] count] > 0) ? resData[@"totalDatas"] : (([dict[@"totalDatas"] isKindOfClass:NSArray.class] && [dict[@"totalDatas"] count] > 0) ? dict[@"totalDatas"] : ([resData[@"friendRanking"] isKindOfClass:NSArray.class] ? resData[@"friendRanking"] : ([dict[@"friendRanking"] isKindOfClass:NSArray.class] ? dict[@"friendRanking"] : nil)))) : nil;
            if (rankTotalArr.count > 0) {
                NSMutableDictionary *fr = [[AntForestManager sharedInstance] friendsRank];
                NSMutableDictionary *fn = [[AntForestManager sharedInstance] friendsName];
                BOOL nameUpdated = NO;
                for(NSDictionary *dictTotalRank in rankTotalArr) {
                    NSString *userId = [AntForestManager extractUserIdFromDictionary:dictTotalRank];
                    if (!userId.length) continue;
                    if (self.enableAutoRevive && canReviveFriendBubble(dictTotalRank)) {
                        [self queueAutoReviveForUser:userId];
                    }
                    NSString *rank = [dictTotalRank objectForKey:@"rank"];
                    NSString *uid = [AntForestManager extractUserIdFromDictionary:dictTotalRank];
                    if (uid.length) {
                        if (rank) [fr setObject:rank forKey:uid];
                        [self mergeContactInfo:dictTotalRank forUserId:uid];
                        nameUpdated = YES;
                    }
                }
                [self ensureFriendProfilesLoaded];
                NSDictionary *frSnapshot = [fr copy];
                NSDictionary *fnSnapshot = nil;
                @synchronized(self) { fnSnapshot = nameUpdated ? [fn copy] : nil; }
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    NSData *rankData = [NSKeyedArchiver archivedDataWithRootObject:frSnapshot requiringSecureCoding:NO error:nil];
                    if (rankData) {
                        [[NSUserDefaults standardUserDefaults] setObject:rankData forKey:@"cachedFriendsRank"];
                    }
                    if (fnSnapshot) {
                        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:fnSnapshot requiringSecureCoding:NO error:nil];
                        if (data) {
                            [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"friendsName"];
                        }
                    }
                });
                if (self.isScanRunning) {
                    self.lastSilentRankCallbackId = nil;
                    // 严禁将全量森林好友排行榜盲扫给海洋 cleanFriendOcean（避免触发风控），海洋好友清理仅由 queryOceanFriendList 服务端列表驱动
                    // 仅在设置页手动刷新浇水列表时执行分页补全，日常自动扫描绝不自动翻页覆盖
                    BOOL shouldPaginate = waterFriendRefreshPending;
                    if (shouldPaginate) {
                        BOOL hasMore = [resData[@"hasMore"] boolValue] || [resData[@"hasNext"] boolValue];
                        NSInteger nextIndex = [resData[@"nextStartIndex"] integerValue] ?: [resData[@"startIndex"] integerValue] + rankTotalArr.count;
                        if ((hasMore || rankTotalArr.count >= 200) && nextIndex > 0 && nextIndex < 1000) {
                            if (nextIndex > self.lastRankFetchedIndex) {
                                self.lastRankFetchedIndex = nextIndex;
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1000 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                                    [self queryRankPage:nextIndex];
                                });
                            }
                        }
                    }
                }
            }
            
            
        }
    }
    @catch (NSException *exception) {
        //FileLog(@"Exception caught: %@, reason: %@, stack trace: %@", exception.name, exception.reason, exception.callStackSymbols);
        // 捕获异常的代码
        [Tool Alert:[exception description]];
    }
}



@end
