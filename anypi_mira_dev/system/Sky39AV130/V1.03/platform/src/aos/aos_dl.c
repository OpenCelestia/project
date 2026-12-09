/* Aos dlopen/dlsym shim for statically linked SO modules (settings.json
 * modules so_path): ipc_cam and studio (see services/studio/src/studio.c).
 * app_main dlopen()s the so_path basename, dlsym("module_init"/"module_start");
 * this table routes each virtual .so name to the statically linked module. */
#include <dlfcn.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern int module_init(const char *config_path);
extern int module_start(void);
/* studio renames its entries under KERNEL_AOS to avoid clashing with ipc_cam's
 * module_* in the single user.elf link (services/studio/include/studio.h).
 * Weak: CONFIG_APP_STUDIO=n keeps the link working, dlsym just fails. */
extern int studio_module_init(const char *config_path) __attribute__((weak));
extern int studio_module_start(void) __attribute__((weak));

typedef struct
{
    const char *so_name;
    const char *mod_name;
    int (*init)(const char *config_path);
    int (*start)(void);
} aos_so_module_t;

static const aos_so_module_t k_so_modules[] = {
    { "libipc_cam_app.so", "ipc_cam", module_init, module_start },
    { "libstudio.so", "studio", studio_module_init, studio_module_start },
};
#define K_SO_MODULE_N (sizeof(k_so_modules) / sizeof(k_so_modules[0]))

static char s_dlerror[128];
/* handle value = table index + 1, 0 = nothing open */
static intptr_t s_open_handle;

static int so_name_index(const char *filename)
{
    size_t flen;

    if (filename == NULL || filename[0] == '\0')
        return -1;
    flen = strlen(filename);
    for (size_t i = 0; i < K_SO_MODULE_N; i++)
    {
        const char *so = k_so_modules[i].so_name;
        size_t slen = strlen(so);
        if (flen >= slen && strcmp(filename + (flen - slen), so) == 0)
            return (int)i;
    }
    return -1;
}

void *dlopen(const char *filename, int flags)
{
    (void)flags;
    s_dlerror[0] = '\0';
    int idx = so_name_index(filename);
    if (idx < 0) {
        snprintf(s_dlerror, sizeof(s_dlerror), "dlopen: no static module for %s",
                 filename ? filename : "(null)");
        return NULL;
    }
    s_open_handle = (intptr_t)idx + 1;
    return (void *)s_open_handle;
}

void *dlsym(void *handle, const char *symbol)
{
    s_dlerror[0] = '\0';
    intptr_t h = (intptr_t)handle;
    if (h <= 0 || h > (intptr_t)K_SO_MODULE_N || h != s_open_handle || symbol == NULL) {
        snprintf(s_dlerror, sizeof(s_dlerror), "dlsym: bad handle");
        return NULL;
    }
    const aos_so_module_t *mod = &k_so_modules[h - 1];
    if (strcmp(symbol, "module_init") == 0)
        return (void *)(uintptr_t)mod->init;
    if (strcmp(symbol, "module_start") == 0)
        return (void *)(uintptr_t)mod->start;
    snprintf(s_dlerror, sizeof(s_dlerror), "dlsym: %s not in %s", symbol, mod->mod_name);
    return NULL;
}

int dlclose(void *handle)
{
    (void)handle;
    s_open_handle = 0;
    s_dlerror[0] = '\0';
    return 0;
}

char *dlerror(void)
{
    if (s_dlerror[0] == '\0')
        return NULL;
    return s_dlerror;
}

int dladdr(const void *addr, Dl_info *info)
{
    (void)addr;
    if (info)
        memset(info, 0, sizeof(*info));
    return 0;
}

__attribute__((weak)) int sigaction(int signum, const struct sigaction *act,
                                  struct sigaction *oldact)
{
    (void)signum;
    (void)act;
    (void)oldact;
    return 0;
}

__attribute__((weak)) void app_entry(void)
{
    extern int main(int argc, char **argv);
    char *argv[] = { "main", NULL };

    (void)main(1, argv);
}
