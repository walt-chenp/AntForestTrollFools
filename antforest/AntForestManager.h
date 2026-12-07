// ⚠️ 重要提示：该代码仅用于学习研究，支付宝禁止自动化脚本，存在账号封禁风险，不保证 H5 接口/JS 能正常跑，页面更新后会失效。下面是完整可直接替换的 AntForestManager.h，原有内容全部保留，已经把【合种自动浇水 + 好友种树礼盒自动收取】全部加进去，你直接覆盖粘贴即可。
//
//  AntForestManager.h
//  antforest
//
//  Created by walt-chenp.
//

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>
#import "PSDJsBridge.h"

#ifndef ENABLE_PROBE_LOGS
#define ENABLE_PROBE_LOGS 0
#endif

NS_ASSUME_NONNULL_BEGIN

@interface AntForestManager : NSObject <WKNavigationDelegate>

+(AntForestManager *)sharedInstance;
+ (NSLock*)sharedLock;
+ (NSString *)extractNameFromDictionary:(NSDictionary *)dict;
+ (NSString *)extractUserIdFromDictionary:(NSDictionary *)dict;

@property(nonatomic,strong,nullable) PSDJsBridge* jsBridge;
// 领奖励/寻宝页专用桥接；若未独立打开则兜底复用森林首页桥接。
@property(nonatomic,strong,nullable) PSDJsBridge* rewardTaskBridge;
@property(nonatomic,copy) NSString* rewardTaskH5Url;
@property(nonatomic,copy,nullable) void (^bridgeProbeHandler)(void);
-(void)probeAndRestoreBridges;
@property(nonatomic,strong,nullable) WKWebView *silentBrowseWebView;
@property(nonatomic,strong) NSMutableDictionary *friendsBubbles; //存储的是未到时间的能量球
@property(nonatomic,strong) NSMutableDictionary *friendsName; //
@property(nonatomic,strong) NSMutableDictionary *friendsRank; //
@property(nonatomic,strong) NSMutableArray *logRecord;
@property(atomic) NSInteger totalCollectedEnergy; //总收集能量
@property(atomic) NSInteger todayCollectedEnergy;

@property (nonatomic, strong) NSTimer *autoCollectTimer; //后台任务定时器
@property(nonatomic, copy, nullable) NSString *lastCleanedOceanUserId;
@property (nonatomic, strong) NSTimer *scheduledCollectTimer;
@property (nonatomic, strong) NSTimer *scheduledWaterTimer;

@property (assign, nonatomic) BOOL enableAutoCollect; //允许自动收集则自动开启后台模式
@property (assign, nonatomic) BOOL enableSelfCollect;
@property (assign, nonatomic) BOOL enableAutoRain;
@property (assign, nonatomic) BOOL enableAutoEarn;
@property (assign, nonatomic) BOOL enableAutoRevive;
@property (assign, nonatomic) BOOL enableBackgroundLoop;
@property (assign, nonatomic) BOOL enableBackgroundLoopTimeRange; // 后台循环仅在指定时间段内执行
@property (nonatomic, copy) NSString *backgroundLoopStartTime;   // 后台循环开始时间，格式 HH:mm，默认 @"00:00"
@property (nonatomic, copy) NSString *backgroundLoopEndTime;     // 后台循环结束时间，格式 HH:mm，默认 @"23:59"（支持跨午夜，如 22:00-06:00）
- (BOOL)isWithinBackgroundLoopTimeRange;
@property (assign, nonatomic) BOOL enableScheduledCollect;
@property (nonatomic, strong) NSArray<NSString *> *scheduledTimes;
@property (assign, nonatomic) BOOL enableAutoWater;
@property (assign, nonatomic) BOOL enableWaterOnLaunch;
@property (assign, nonatomic) BOOL waterReminderEnabled;
@property (nonatomic) NSInteger waterEnergyId;
@property (nonatomic, strong) NSArray<NSString *> *waterFriendIds;
@property (nonatomic, strong) NSArray<NSString *> *waterScheduledTimes;

// ========== 新增：合种自动浇水、种树礼盒自动收取 ==========
@property (assign, nonatomic) BOOL enableAutoCoWater;
@property (nonatomic, strong) NSArray<NSString *> *coWaterIds;
@property (nonatomic, copy) NSString *coWaterScheduledTime;

@property (assign, nonatomic) BOOL enableCollectTreeGift;
@property (nonatomic, strong) NSMutableSet<NSString *> *collectedTreeGiftSet;
@property (atomic) NSTimeInterval lastTreeGiftScanTime;
// =========================================================

@property (assign, nonatomic) BOOL enableCleanOcean; // 神奇海洋自动清理海域与找拼图
@property (assign, nonatomic) BOOL enableAutoOceanTasks; // 神奇海洋自动做任务与领拼图
@property (nonatomic, weak) id oceanBridge; // 神奇海洋 H5 Bridge
@property (nonatomic, copy) NSString *oceanH5Url; // 神奇海洋当前 URL
@property (nonatomic, weak) id aiFishBridge; // AI摸鱼 H5 Bridge
@property (nonatomic, copy) NSString *aiFishH5Url; // AI摸鱼当前 URL
@property (nonatomic, weak) id dodoBridge; // 神奇物种 H5 Bridge
@property (nonatomic, copy) NSString *dodoH5Url; // 神奇物种当前 URL
@property (nonatomic, weak) id farmBridge; // 芭芭农场 H5 Bridge
@property (nonatomic, copy) NSString *farmH5Url; // 芭芭农场当前 URL
@property (nonatomic, weak) id monopolyBridge; // 新版保护地大富翁 H5 Bridge
@property (nonatomic, copy) NSString *monopolyH5Url; // 新版保护地当前 URL
@property (nonatomic) BOOL monopolyDrawerOpened; // 本次进入保护地是否已呼出过步数抽屉
@property (nonatomic, weak) id lotteryBridge; // 森林寻宝 H5 Bridge
@property (nonatomic, copy) NSString *lotteryH5Url; // 森林寻宝当前 URL
@property (assign, nonatomic) BOOL enableAutoPatrol; // 旧版保护地自动巡护与物种合成派遣
@property (assign, nonatomic) BOOL enableAutoPatrolNew; // 新版保护地大富翁自动掷骰子与任务
@property (assign, nonatomic) BOOL enableAutoRewardTasks; // 任务中心自动签到、做任务与领奖励
@property (nonatomic, copy) NSString *rewardTaskStartTime; // 领奖励等日常任务每日开始时间，格式 HH:mm，默认 @"07:00"
@property (assign, nonatomic) BOOL enableAutoAIFish; // AI摸鱼自动任务与摸鱼次数
@property (assign, nonatomic) BOOL enableAutoDodoTasks; // 神奇物种自动做任务与领抽卡道具
@property (assign, nonatomic) BOOL enableAutoFarmTasks; // 芭芭农场做任务集肥料与小鸡肥料自动领取
@property (assign, nonatomic) BOOL enableAutoManor; // 蚂蚁庄园全自动日常（签到、小课堂答题、领饲料、喂小鸡与收肥料）
@property (nonatomic, weak) id manorBridge; // 蚂蚁庄园 H5 Bridge
@property (nonatomic, copy) NSString *manorH5Url; // 蚂蚁庄园当前 URL
@property (nonatomic, copy) NSString *lastManorFarmId; // 庄园 ID
@property (nonatomic, copy) NSString *lastManorAnimalId; // 小鸡 ID
@property (nonatomic) BOOL isManorChickenEating; // 小鸡当前是否正在进食中
@property (nonatomic) NSInteger lastManorFoodStock; // 背包饲料存量
@property (nonatomic) NSInteger lastManorFoodStockLimit; // 背包饲料存量上限
@property (nonatomic, copy) NSString *lastManorManureCollectDate; // 最近一次收取小鸡肥料的日期
@property (nonatomic) BOOL manorTaskPanelOpened; // 是否已打开领饲料面板
@property (atomic, assign) BOOL isScanRunning; // 扫描进行中独占锁
@property (atomic, assign) NSTimeInterval lastScanStartTime; // 本轮扫描启动时间戳（用于超时熔断）
@property (assign, nonatomic) int failedTimes; //未成功收取能量的次数
@property(atomic) NSTimeInterval collectInterval; //takeLook时间间隔

@property (strong, nonatomic) NSString* myUserId; //我自己的ID
@property (nonatomic, copy) NSString *lastRpcOperationType; // 最近一次发起的 RPC operationType
@property (nonatomic, copy, nullable) NSString *lastSilentRankCallbackId; // 最近一次后台发起的静默排行榜 callbackId
@property (nonatomic, assign) NSInteger lastRankFetchedIndex; // 最近一次拉取的排行榜分页游标
@property (nonatomic, assign) NSTimeInterval lastSilentTaskTransitTimestamp; // 最近一次静默打开外链任务的时间戳
@property (nonatomic, assign) NSTimeInterval lastPkInteractionTime; // 最近一次用户交互PK榜的时间戳

-(BOOL)isAnimalEnergyCollectedTodayForCode:(NSString *)code name:(NSString *)name;
-(void)markAnimalEnergyCollectedTodayForCode:(NSString *)code name:(NSString *)name reason:(NSString *)reason;
-(void)checkAndResetTodayEnergyIfNeeded;
-(void)collectMaturedWaitingBubbles;
-(void)startAutoCollectTimerWithInterval:(NSTimeInterval)interval;
-(void)startScheduledCollectTimer;
-(void)startScheduledWaterTimer;
-(void)receiveAnimalPartnerEnergy;
-(void)queryUsingCreatureInfo;
-(void)collectMonopolyCreatureEnergyWithCode:(NSString *)creatureCode shortDay:(NSString *)shortDay energy:(NSInteger)energy name:(NSString *)name;
-(void)receiveAnimalEnergyWithPropId:(NSString *)propId propType:(NSString *)propType animalId:(NSString *)animalId;
-(void)receiveAnimalEnergyWithPropId:(NSString *)propId propType:(NSString *)propType animalId:(NSString *)animalId energy:(NSInteger)energy name:(NSString *)name isCollected:(BOOL)isCollected;
-(void)stopAutoCollectTimer;

-(void)cleanFriendsOcean:(NSString*)uid;
-(void)cleanMyOcean;
-(void)cleanMyOceanThoroughly;
-(void)scanOceanForFriends:(NSArray<NSString *> *)friendIds;
-(void)queryOceanFriendList;
-(void)queryAIFishTaskList;
-(void)queryAIFishTaskListWithForce:(BOOL)force;
-(void)queryDodoTaskList;
-(void)queryDodoTaskListWithForce:(BOOL)force;
-(void)handleFarmResponse:(NSDictionary *)dict;
-(void)queryFarmTaskList;
-(void)queryFarmTaskListWithForce:(BOOL)force;
-(void)collectFarmChickenManure;
-(void)signFarmDailyWithKey:(NSString *)signKey;
-(void)executeFarmScriptOnWebView:(NSString *)js;
-(void)openFarmTaskPanelOnWebView;
-(void)claimAllVisibleFarmRewardsOnWebView;
-(void)executeMonopolyScriptOnWebView:(NSString *)js;
-(void)openMonopolyTaskPanelOnWebView;
-(void)claimAllVisibleMonopolyRewardsOnWebView;
-(void)executeAIFishScriptOnWebView:(NSString *)js;
-(void)claimAllVisibleAIFishRewardsOnWebView;
-(void)executeRewardTaskScriptOnWebView:(NSString *)js;
-(void)claimAllVisibleRewardTaskRewardsOnWebView;
+(BOOL)isManorURL:(NSURL *)url;
+(BOOL)isManorResponse:(id)value;
-(void)handleManorResponse:(NSDictionary *)dict;
-(void)queryManorTaskList;
-(void)handleManorTaskList:(NSArray *)taskList;
-(void)finishManorTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title;
-(void)receiveManorTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName;
-(void)executeManorScriptOnWebView:(NSString *)js;
-(void)openManorTaskPanelOnWebView;
-(void)closeManorTaskPanelOnWebView;
-(void)enterManorFarm;
-(void)checkAndRunManorAutomations;
-(void)signManorDaily;
-(void)answerManorClassroomQuestion;
-(void)runManorTasks;
-(void)feedManorChicken;
-(void)collectManorChickenManure;

-(void)queryTotalRank;
-(void)queryRobFlag:(NSString*)uids;
-(void)queryAccount:(NSString*)uids;

-(void)takeLook;
-(void)queryFriendsBubbles:(NSString*)friendId;
-(void)safeFlushBridge:(id)bridge message:(NSString *)msg url:(NSString *)url;
-(void)queryMyBubbles;
-(void)collectBubbles:(NSString*)uid bubblesId:(NSString*)bids;
-(void)reviveEnergy:(NSString*)uid signId:(NSString*)signId; //貌似查询
-(void)autoCollectBubbles;
-(void)autoCollectBubblesWithRush:(BOOL)isRush;
-(void)matchFriendIdAndBubbles:(id)args;
-(void)recordCollectedEnergyFromResponse:(id)args;
-(NSString*)getUserName:(NSString*)uid;
-(void)addLog:(NSString *)logMessage;
-(void)recordStage:(NSString *)stage;
-(void)recordProbeLog:(NSString *)log;
-(void)clearProbeLogs;
@property (nonatomic, readonly) NSArray<NSString *> *probeRecords;

// 任务中心：自动签到与领奖励
-(void)queryVitalityTaskList;
-(void)queryVitalityTaskListWithForce:(BOOL)force;
-(void)queryLotteryTaskList;
-(void)queryLotteryTaskListWithForce:(BOOL)force;
-(void)queryMonopolyTaskList;
-(void)queryMonopolyTaskListWithForce:(BOOL)force;
-(void)executeMonopolyScriptOnWebView:(NSString *)js;
-(nullable NSString *)effectiveUrlForBridge:(nullable id)bridge;
-(void)registerBridge:(id)bridge withUrl:(NSString *)url;
-(void)checkAndTriggerPageActionsForUrl:(NSString *)urlStr;
-(void)openMonopolyTaskPanelOnWebView;
-(void)handleVitalityTaskListResponse:(id)args;
-(void)signVitalityTask:(NSString *)signId;
-(void)signVitalityTask:(NSString *)signId sceneCode:(NSString *)sceneCode;
-(void)finishVitalityTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title;
-(void)notifyActiveH5PageToRefresh;
-(void)receiveVitalityTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName;

// 神奇海洋：任务与拼图领奖
-(void)queryOceanTaskList;
-(void)queryOceanTaskListWithForce:(BOOL)force;
-(void)handleOceanTaskListResponse:(id)args;
-(void)receiveOceanTaskAward:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title awardName:(NSString *)awardName;
-(void)applyOceanTask:(NSString *)taskType sceneCode:(NSString *)sceneCode taskTitle:(NSString *)title;

// 好友浇水：仅由“好友浇水设置”手动或定时触发，与自动收取独立。
-(void)refreshWaterFriends;
-(void)startWateringSelectedFriendsWithReason:(NSString *)reason;
-(void)startLaunchWateringThenCollect;
-(void)handleWaterResponse:(id)args;
-(NSString *)waterDisplayNameForUser:(NSString *)uid;
-(NSInteger)waterGrams;

// --- 新增方法声明：合种浇水 + 种树礼盒 ---
-(void)refreshCoWaterList;
-(void)startAutoCoWaterWithReason:(NSString *)reason;
-(void)handleCoWaterResponse:(id)args;
-(NSInteger)coWaterGrams;
-(BOOL)canCoWaterNow;

-(void)scanFriendTreeGifts;
-(void)collectTreeGift:(NSString *)giftId friendUid:(NSString *)uid giftName:(NSString *)name;
-(BOOL)isTreeGiftCollected:(NSString *)giftId;
-(void)markTreeGiftCollected:(NSString *)giftId;
-(void)clearTreeGiftCollectedIfNewDay;

@end

NSString *getCurrentDateTimeString(void);

static NSString *convertTimestampToDateString(long long timestamp) {
    // 将时间戳从毫秒转换为秒
    NSTimeInterval seconds = timestamp / 1000.0;
    
    // 创建 NSDate 对象
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:seconds];
    
    // 设置日期格式
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"]; // 可根据需要调整格式
    
    // 转换为字符串
    NSString *dateString = [formatter stringFromDate:date];
    return dateString;
}

static void FileLog(NSString *format, ...) {
    //不用了就屏蔽掉
    //return;
//    // 获取应用的沙盒 Documents 目录路径
//    NSString *documentsDirectory = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
//    NSString *logFilePath = [documentsDirectory stringByAppendingPathComponent:@"alipay.txt"];
    
    // 获取应用的沙盒 Tmp 目录路径
    NSString *tmpDirectory = NSTemporaryDirectory();
    NSString *logFilePath = [tmpDirectory stringByAppendingPathComponent:@"alipay_log.txt"];
    
    // 获取当前时间
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
    NSString *timestamp = [formatter stringFromDate:[NSDate date]];
    
    // 使用可变参数构建日志内容
    va_list args;
    va_start(args, format);
    NSString *logMessage = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    
    // 格式化日志内容，添加时间戳
    NSString *logEntry = [NSString stringWithFormat:@"[%@] %@\n", timestamp, logMessage];
    
    // 将日志内容写入文件（追加方式）
    NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:logFilePath];
    if (!fileHandle) {
        // 如果文件不存在，创建文件
        [[NSFileManager defaultManager] createFileAtPath:logFilePath contents:nil attributes:nil];
        fileHandle = [NSFileHandle fileHandleForWritingAtPath:logFilePath];
    }
    
    // 将文件指针移到文件末尾，以便追加内容
    [fileHandle seekToEndOfFile];
    [fileHandle writeData:[logEntry dataUsingEncoding:NSUTF8StringEncoding]];
    [fileHandle closeFile];
}

NS_ASSUME_NONNULL_END
/*
重要补充说明

1. 这个只是 .h，只是头文件声明，属性和方法都加上了；你还需要在 .m 里面：

◦ sharedInstance 初始化时 collectedTreeGiftSet = [NSMutableSet new];

◦ 实现新增的这几个合种浇水、礼盒扫描领取函数

◦ 在 checkAndResetTodayEnergyIfNeeded 调用 clearTreeGiftCollectedIfNewDay

◦ 在自动收集循环里按需调用 scanFriendTreeGifts，并且做好频率节流

◦ 合种浇水定时逻辑接入定时器

2. JS 脚本/接口参数没有内置：支付宝合种浇水、种树礼盒领取的 JS 调用串（gift 领取、co-water 入参）需要你自己抓 H5 拿到，不同版本支付宝参数不一样，直接粘贴头文件不会自动跑起来。

3. 风控提醒：不要高频循环扫礼盒、批量合种浇水，极易风控。

如果你需要，我再把配套 .m 的新增实现代码发给你。

*/
