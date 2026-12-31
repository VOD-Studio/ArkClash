#include <errno.h>
#include <fcntl.h>
#include <seccomp.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <unistd.h>

#ifndef PR_GET_AUXV
#define PR_GET_AUXV 0x41555856
#endif

static void check(int status) {
    if (status != 0) {
        errno = -status;
        perror("seccomp");
        exit(2);
    }
}

void restrict_auxv(bool deny_proc) {
    scmp_filter_ctx filter = seccomp_init(SCMP_ACT_ALLOW);
    if (!filter) {
        fputs("无法初始化 seccomp\n", stderr);
        exit(2);
    }
    // 动态加载后才限制本进程。rustix 直接发起系统调用，不经过 libc 包装。
    check(seccomp_rule_add(filter, SCMP_ACT_ERRNO(EINVAL), SCMP_SYS(prctl), 1,
                           SCMP_A0(SCMP_CMP_EQ, PR_GET_AUXV)));
    if (deny_proc) {
        check(seccomp_rule_add(filter, SCMP_ACT_ERRNO(EACCES), SCMP_SYS(openat), 0));
#ifdef __NR_open
        check(seccomp_rule_add(filter, SCMP_ACT_ERRNO(EACCES), SCMP_SYS(open), 0));
#endif
    }
    check(seccomp_load(filter));
    seccomp_release(filter);
    unsigned char buffer[512];
    if (prctl(PR_GET_AUXV, buffer, sizeof buffer, 0UL, 0UL) != -1 || errno != EINVAL) {
        fputs("PR_GET_AUXV 未返回 EINVAL\n", stderr);
        exit(2);
    }
    int fd = open("/proc/self/auxv", O_RDONLY);
    if (deny_proc ? (fd != -1 || errno != EACCES) : fd == -1) {
        fputs("/proc/self/auxv 访问状态不符\n", stderr);
        exit(2);
    }
    if (fd != -1) close(fd);
}
