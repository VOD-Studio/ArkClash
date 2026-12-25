// 与 core/rust/arkclash-core 导出的 libclash.so C 接口同步。
#ifndef ARKCLASH_CORE_H
#define ARKCLASH_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

// Starts the core with a JSON options object. Returns NULL on success or an
// error message to release with ArkClashFree.
char *ArkClashStart(char *optionsJSON);
char *ArkClashStop(void);
// 工作线程按压力等级归还闲置内存，接受请求返回 1。
// level：0=空闲/预热回收，1=低内存，2=严重低内存；越界值按就近有效等级处理。
int ArkClashReclaimMemory(int level);
// 成功返回 NULL；错误与状态 JSON 均由调用方用 ArkClashFree 释放。
char *ArkClashAttachTun(int fd, char *optionsJSON, char *bootId, char *profile,
                       unsigned long long configRevision);
char *ArkClashDetachTun(void);
char *ArkClashUpdateVpnState(char *intent, char *forward, int vpnCreated);
char *ArkClashRuntimeStatus(void);
// path/profile 为空时清空已断开的配置。expectedProfile 为 NULL 表示不检查，
// 空串表示只接受空内核；成功返回 NULL，否则用 ArkClashFree 释放错误。
char *ArkClashReload(char *path, char *profile, char *expectedProfile);
// 预先下载 path（配置目录下的文件）里本地还没有的
// rule-provider，第一次热切换到它时不用等。 返回 JSON {"downloaded":n} 或
// {"error":"..."}；会阻塞，只能在工作线程上调用；用 ArkClashFree 释放。
char *ArkClashPrefetch(char *path);
// 经内核下载，参数和结果都是 JSON（ark-subfetch 的 Request、Result）。
// 会阻塞到请求结束，只能在工作线程上调用；结果用 ArkClashFree 释放。
char *ArkClashFetch(char *requestJSON);

// 命令回调：内核收到经 controller 鉴权的 profiles/vpn POST 后调用。
// name 带 profiles/ 或 vpn/ 前缀；name/body 只在回调期间有效，用
// ArkClashReply 回复同一个 id。
typedef void (*ArkClashCommandHandler)(long long id, const char *name,
                                       const char *body);
void ArkClashSetCommandHandler(ArkClashCommandHandler handler);
// status 是 HTTP 状态码，body 是 JSON；body 的所有权留在调用方。
void ArkClashReply(long long id, int status, char *body);
// 推一条事件（JSON 对象）给订阅 /arkclash/events 的界面；所有权留在调用方。
void ArkClashEmit(char *eventJSON);
// 正在运行的配置编号，没在运行时是空串；用 ArkClashFree 释放。
char *ArkClashRunningProfile(void);
// Returns the mihomo version; release with ArkClashFree.
char *ArkClashVersion(void);
void ArkClashFree(char *p);

#ifdef __cplusplus
}
#endif

#endif // ARKCLASH_CORE_H
