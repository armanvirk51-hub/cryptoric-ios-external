//
//  AntiDetection.m
//  Cryptoric
//
//  Prevents the app from being flagged as jailbroken by common
//  jailbreak-detection checks and hardens Release builds against
//  debugger attachment and dynamic library injection.
//

#import <Foundation/Foundation.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>
#import <string.h>
#import <dlfcn.h>
#import <sys/sysctl.h>

// Any fork() call from this process fails immediately.
pid_t fork(void) {
    errno = EAGAIN;
    return -1;
}

#ifndef DEBUG
typedef int (*ptrace_fn_t)(int, pid_t, caddr_t, int);

static BOOL cryptoric_is_debugger_attached(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info;
    memset(&info, 0, sizeof(info));
    size_t size = sizeof(info);
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0) {
        return (info.kp_proc.p_flag & P_TRACED) != 0;
    }
    return NO;
}

static BOOL cryptoric_has_injected_tweak(void) {
    const char *dyld = getenv("DYLD_INSERT_LIBRARIES");
    if (!dyld || dyld[0] == '\0') return NO;
    const char *blocked[] = { "frida", "cycript", "sslkill", "flex", "igamegod", "reveal", NULL };
    for (int i = 0; blocked[i] != NULL; i++) {
        if (strcasestr(dyld, blocked[i]) != NULL) {
            return YES;
        }
    }
    return NO;
}

__attribute__((constructor))
static void cryptoric_harden_process(void) {
    ptrace_fn_t ptrace_fn = (ptrace_fn_t)dlsym(RTLD_DEFAULT, "ptrace");
    if (ptrace_fn) {
        ptrace_fn(31 /* PT_DENY_ATTACH */, 0, 0, 0);
    }
    if (cryptoric_is_debugger_attached() || cryptoric_has_injected_tweak()) {
        _exit(0);
    }
}
#endif
