#include <libproc.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <sys/resource.h>

/* Reading another process keeps the sampler's own CPU and allocations out of the measurement. */
int sample_process(int pid, double *cpu_seconds, uint64_t *memory_bytes) {
    struct rusage_info_v4 usage;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage) != 0) return -1;
    mach_timebase_info_data_t clock;
    mach_timebase_info(&clock);
    double seconds_per_tick = (double)clock.numer / clock.denom / 1e9;
    cpu_seconds[0] = usage.ri_user_time * seconds_per_tick;
    cpu_seconds[1] = usage.ri_system_time * seconds_per_tick;
    memory_bytes[0] = usage.ri_resident_size;
    memory_bytes[1] = usage.ri_phys_footprint;
    memory_bytes[2] = usage.ri_lifetime_max_phys_footprint;
    return 0;
}
