#ifdef __APPLE__
#include <fcntl.h>
#include <pthread/qos.h>
#include <stdint.h>
#include <string.h>
#include <sys/resource.h>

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

int litlink_set_bg_priority(void) {
    (void)setpriority(PRIO_PROCESS, 0, 10);
    (void)pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    return 0;
}
#endif
