#ifdef __APPLE__
#include <fcntl.h>
#include <stdint.h>
#include <string.h>

int litlink_phys_offset(int fd, uint64_t *out_offset) {
    struct log2phys l2p;
    memset(&l2p, 0, sizeof(l2p));
    if (fcntl(fd, F_LOG2PHYS, &l2p) != 0) {
        return -1;
    }
    if (out_offset != NULL) {
        *out_offset = (uint64_t)l2p.l2p_devoffset;
    }
    return 0;
}
#endif
