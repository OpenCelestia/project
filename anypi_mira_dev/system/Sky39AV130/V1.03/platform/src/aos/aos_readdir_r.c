// SPDX-License-Identifier: Apache-2.0
/*
 * readdir_r - removed from the reent-small newlib (V1.02+ toolchain), but
 * hardware/network net.c still calls it once the Ethernet HAL is compiled in.
 * readdir() itself serializes internally per DIR stream in newlib, so a plain
 * readdir + struct copy satisfies the contract for the single-threaded caller.
 */

#include <dirent.h>
#include <errno.h>
#include <string.h>

int readdir_r(DIR *dirp, struct dirent *entry, struct dirent **result)
{
    struct dirent *ent;

    if (dirp == NULL || entry == NULL || result == NULL)
        return EINVAL;

    ent = readdir(dirp);
    if (ent == NULL) {
        *result = NULL;
        return 0; /* end of stream */
    }

    memcpy(entry, ent, sizeof(*entry));
    *result = entry;
    return 0;
}
