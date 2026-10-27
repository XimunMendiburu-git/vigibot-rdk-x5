#define _GNU_SOURCE

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <poll.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include <wiringPi.h>

#define MOTOR_HZ 250
#define SERVO_HZ 50
#define MOTOR_PERIOD_NS (1000000000L / MOTOR_HZ)
#define SERVO_PERIOD_NS (1000000000L / SERVO_HZ)
#define MAX_SOFT_CHANNELS 32
/* Same envelope as the validated softPWM.cpp sweep (avoid 500/2500 stalls). */
#define PULSE_MIN_US 600
#define PULSE_MAX_US 2400
/* Ignore sub-noise command spam from Node refreshes (not a motion filter). */
#define SERVO_CMD_HYST_US_DEFAULT 8

typedef enum {
    SOFT_NONE = 0,
    SOFT_MOTOR,
    SOFT_SERVO,
} soft_mode_t;

typedef struct {
    int bcm;
    int physical;
    soft_mode_t mode;
    int value;               /* pulse currently emitted (µs), 0 = off */
    int target;              /* commanded pulse (µs), snapped each frame */
    int64_t last_change_ns;  /* last target change (idle detach) */
    long period_ns;          /* motor soft-PWM period (pwmFrequency) */
    bool running;
    pthread_t thread;
    pthread_mutex_t lock;
} soft_channel_t;

static int servo_cmd_hyst_us = SERVO_CMD_HYST_US_DEFAULT;
/* 0 = keep 50 Hz forever; >0 = release pin after idle (stops hold buzz). */
static int servo_idle_detach_ms = 700;

typedef struct {
    int bcm;
    int group;
    int channel;
    char chip[PATH_MAX];
    bool exported;
    bool enabled;
    long period_ns;
} hardware_channel_t;

static volatile sig_atomic_t stopping = 0;
static const char *gpio_sock_path = "/run/vigi-gpio.sock";
static int gpio_sock_lfd = -1;
static pthread_t gpio_sock_thread;
static bool gpio_sock_thread_running = false;
static pthread_mutex_t cmd_lock = PTHREAD_MUTEX_INITIALIZER;
static soft_channel_t soft_channels[MAX_SOFT_CHANNELS];
static int soft_count = 0;
static bool hardware_pwm_enabled = false;
static pthread_mutex_t channels_lock = PTHREAD_MUTEX_INITIALIZER;
static bool left_ir_prepared = false;
static bool servo_mlocked = false;
static int ncpus = 1;
/* CPU for the single sequential servo engine; -1 = last online CPU. */
static int servo_cpu_base = -1;
static pthread_t servo_thread;
static bool servo_thread_running = false;

/*
 * Official Vigibot Raspberry Pi BCM numbering mapped to the physical RDK X5
 * header. wiringPiSetupPhys() lets the C helper keep this mapping explicit.
 */
static int bcm_to_physical(int bcm)
{
    switch (bcm) {
    case 1: return 28;
    case 4: return 7;
    case 5: return 29;
    case 6: return 31;
    case 7: return 26;
    case 8: return 24;
    case 9: return 21;
    case 13: return 33;
    case 16: return 36;
    case 17: return 11;
    case 18: return 12;
    case 19: return 35;
    case 20: return 38;
    case 21: return 40;
    case 22: return 15;
    case 23: return 16;
    case 24: return 18;
    case 25: return 22;
    case 26: return 37;
    case 27: return 13;
    default: return -1;
    }
}

/*
 * Experimental hardware PWM routing. It remains disabled unless explicitly
 * requested after the board pinmux has been validated independently.
 * BCM7 / physical 26 has no hardware PWM and always stays software.
 */
static bool hardware_route(int bcm, int *group, int *channel)
{
    if (!hardware_pwm_enabled) {
        return false;
    }
    switch (bcm) {
    case 5:  *group = 0; *channel = 0; return true;
    case 6:  *group = 0; *channel = 1; return true;
    case 26: *group = 1; *channel = 0; return true;
    case 8:  *group = 1; *channel = 1; return true;
    default: return false;
    }
}

static void add_ns(struct timespec *ts, long ns)
{
    ts->tv_nsec += ns;
    while (ts->tv_nsec >= 1000000000L) {
        ts->tv_nsec -= 1000000000L;
        ts->tv_sec++;
    }
}

static void sleep_until(const struct timespec *deadline)
{
    while (!stopping &&
           clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, deadline, NULL) == EINTR) {
    }
}

static void set_realtime_priority(int priority)
{
    struct sched_param param = {.sched_priority = priority};
    pthread_setschedparam(pthread_self(), SCHED_FIFO, &param);
}

static void pin_self_to_cpu(int cpu)
{
    cpu_set_t set;

    if (cpu < 0 || cpu >= ncpus) {
        return;
    }
    CPU_ZERO(&set);
    CPU_SET((unsigned)cpu, &set);
    if (pthread_setaffinity_np(pthread_self(), sizeof(set), &set) != 0) {
        fprintf(stderr, "affinity cpu=%d failed errno=%d\n", cpu, errno);
    }
}

static int servo_engine_cpu(void)
{
    if (ncpus < 1) {
        ncpus = 1;
    }
    if (servo_cpu_base >= 0 && servo_cpu_base < ncpus) {
        return servo_cpu_base;
    }
    /* Last CPU: keep 0.. for IRQs / Node / encode / BPU. */
    return ncpus > 1 ? ncpus - 1 : 0;
}

static int64_t mono_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

/*
 * Soft-PWM pulse — same pattern as softPWM.cpp:
 * rising edge, busy-wait for width_ns, falling edge. Width is measured from
 * after digitalWrite(HIGH), so late wakeups do not stretch the pulse.
 */
static void emit_servo_pulse(int physical, int pulse_us)
{
    int64_t width_ns;
    int64_t tend;
    int64_t t;

    if (pulse_us < PULSE_MIN_US) {
        pulse_us = PULSE_MIN_US;
    }
    if (pulse_us > PULSE_MAX_US) {
        pulse_us = PULSE_MAX_US;
    }
    width_ns = (int64_t)pulse_us * 1000LL;

    digitalWrite(physical, HIGH);
    tend = mono_ns() + width_ns;
    do {
        t = mono_ns();
    } while (!stopping && t < tend);
    digitalWrite(physical, LOW);
}

/*
 * One SCHED_FIFO engine on a dedicated CPU (softPWM.cpp extended to N pins):
 * emit every active servo pulse sequentially, then sleep until the next 20 ms
 * frame. Avoids N concurrent busy-waits fighting the memory bus.
 *
 * Idle detach: after target is unchanged for servo_idle_detach_ms, drive the
 * pin low (limp). Stops hold-buzz; friction must keep the pose (or set
 * VIGI_SERVO_IDLE_DETACH_MS=0 to keep continuous torque).
 */
static void *servo_engine_loop(void *arg)
{
    struct timespec cycle;
    int cpu = servo_engine_cpu();
    (void)arg;

    set_realtime_priority(80);
    pin_self_to_cpu(cpu);
    mlockall(MCL_CURRENT | MCL_FUTURE);
    servo_mlocked = true;
    fprintf(stderr, "servo engine cpu=%d idle_detach_ms=%d\n", cpu,
            servo_idle_detach_ms);
    clock_gettime(CLOCK_MONOTONIC, &cycle);

    while (!stopping) {
        soft_channel_t *servos[MAX_SOFT_CHANNELS];
        int pulses[MAX_SOFT_CHANNELS];
        int n = 0;
        int64_t now_ns = mono_ns();
        int64_t idle_ns =
            servo_idle_detach_ms > 0
                ? (int64_t)servo_idle_detach_ms * 1000000LL
                : 0;

        pthread_mutex_lock(&channels_lock);
        for (int i = 0; i < soft_count; i++) {
            soft_channel_t *ch = &soft_channels[i];
            int pulse;
            if (ch->mode != SOFT_SERVO) {
                continue;
            }
            pthread_mutex_lock(&ch->lock);
            pulse = ch->target;
            if (idle_ns > 0 && pulse > 0 &&
                now_ns - ch->last_change_ns >= idle_ns) {
                pulse = 0;
            }
            ch->value = pulse;
            pthread_mutex_unlock(&ch->lock);
            servos[n] = ch;
            pulses[n] = pulse;
            n++;
        }
        pthread_mutex_unlock(&channels_lock);

        for (int i = 0; i < n && !stopping; i++) {
            if (pulses[i] > 0) {
                emit_servo_pulse(servos[i]->physical, pulses[i]);
            } else {
                digitalWrite(servos[i]->physical, LOW);
            }
        }

        add_ns(&cycle, SERVO_PERIOD_NS);
        sleep_until(&cycle);

        {
            struct timespec now;
            clock_gettime(CLOCK_MONOTONIC, &now);
            while (now.tv_sec > cycle.tv_sec ||
                   (now.tv_sec == cycle.tv_sec &&
                    now.tv_nsec > cycle.tv_nsec + SERVO_PERIOD_NS)) {
                add_ns(&cycle, SERVO_PERIOD_NS);
            }
        }
    }

    pthread_mutex_lock(&channels_lock);
    for (int i = 0; i < soft_count; i++) {
        if (soft_channels[i].mode == SOFT_SERVO) {
            digitalWrite(soft_channels[i].physical, LOW);
        }
    }
    pthread_mutex_unlock(&channels_lock);
    return NULL;
}

static void *soft_loop(void *arg)
{
    soft_channel_t *ch = arg;
    struct timespec cycle;

    set_realtime_priority(50);
    clock_gettime(CLOCK_MONOTONIC, &cycle);

    while (!stopping) {
        int value;
        soft_mode_t mode;
        long period_ns;
        long high_ns;

        pthread_mutex_lock(&ch->lock);
        value = ch->value;
        mode = ch->mode;
        period_ns = ch->period_ns > 0 ? ch->period_ns : MOTOR_PERIOD_NS;
        pthread_mutex_unlock(&ch->lock);

        add_ns(&cycle, period_ns);

        value = value < 0 ? 0 : value;
        value = value > 255 ? 255 : value;
        high_ns = period_ns * value / 255L;

        if (mode == SOFT_MOTOR && value >= 255) {
            digitalWrite(ch->physical, HIGH);
            sleep_until(&cycle);
            continue;
        }

        if (high_ns > 0) {
            struct timespec falling;
            digitalWrite(ch->physical, HIGH);
            clock_gettime(CLOCK_MONOTONIC, &falling);
            add_ns(&falling, high_ns);
            sleep_until(&falling);
        }
        digitalWrite(ch->physical, LOW);
        sleep_until(&cycle);

        /*
         * Recover from a long scheduler delay without emitting catch-up pulses.
         */
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        if (now.tv_sec > cycle.tv_sec ||
            (now.tv_sec == cycle.tv_sec && now.tv_nsec > cycle.tv_nsec + period_ns)) {
            cycle = now;
        }
    }

    digitalWrite(ch->physical, LOW);
    return NULL;
}

static soft_channel_t *get_soft_channel(int bcm, soft_mode_t mode)
{
    int physical = bcm_to_physical(bcm);
    soft_channel_t *ch;

    if (physical < 0) {
        return NULL;
    }

    pthread_mutex_lock(&channels_lock);
    for (int i = 0; i < soft_count; i++) {
        if (soft_channels[i].bcm == bcm) {
            ch = &soft_channels[i];
            pthread_mutex_unlock(&channels_lock);
            if (ch->mode != mode) {
                return NULL;
            }
            return ch;
        }
    }

    if (soft_count >= MAX_SOFT_CHANNELS) {
        pthread_mutex_unlock(&channels_lock);
        return NULL;
    }

    ch = &soft_channels[soft_count];
    memset(ch, 0, sizeof(*ch));
    ch->bcm = bcm;
    ch->physical = physical;
    ch->mode = mode;
    ch->value = 0;
    ch->target = 0;
    ch->last_change_ns = mono_ns();
    ch->period_ns = MOTOR_PERIOD_NS;
    pthread_mutex_init(&ch->lock, NULL);
    pinMode(physical, OUTPUT);
    digitalWrite(physical, LOW);
    soft_count++;

    if (mode == SOFT_SERVO) {
        if (!servo_thread_running) {
            servo_thread_running =
                pthread_create(&servo_thread, NULL, servo_engine_loop,
                               NULL) == 0;
        }
        ch->running = servo_thread_running;
    } else {
        ch->running = pthread_create(&ch->thread, NULL, soft_loop, ch) == 0;
    }
    pthread_mutex_unlock(&channels_lock);
    return ch->running ? ch : NULL;
}

static int write_text(const char *path, const char *value)
{
    int fd = open(path, O_WRONLY);
    ssize_t len;
    ssize_t written;

    if (fd < 0) {
        return -1;
    }
    len = (ssize_t)strlen(value);
    written = write(fd, value, (size_t)len);
    close(fd);
    return written == len ? 0 : -1;
}

static int wait_for_path(const char *path);

/*
 * BOARD33 / BCM13 is GPIO357 on the second LSIO bank. The RDK WiringPi fork
 * cannot drive this line correctly and PWM3 owns its pinmux after boot.
 * Requesting GPIO357 through gpiolib selects the GPIO mux reliably.
 */
static int set_left_ir(int value)
{
    const char *gpio_path = "/sys/class/gpio/gpio357";

    if (!left_ir_prepared) {
        if (access("/sys/bus/platform/drivers/drobot-pwm/34170000.pwm",
                   F_OK) == 0 &&
            write_text("/sys/bus/platform/drivers/drobot-pwm/unbind",
                       "34170000.pwm") < 0) {
            return -1;
        }

        if (access(gpio_path, F_OK) != 0) {
            if (write_text("/sys/class/gpio/export", "357") < 0 &&
                errno != EBUSY) {
                return -1;
            }
            if (wait_for_path(gpio_path) < 0) {
                return -1;
            }
        }
        if (write_text("/sys/class/gpio/gpio357/direction", "out") < 0) {
            return -1;
        }
        left_ir_prepared = true;
    }

    return write_text("/sys/class/gpio/gpio357/value", value ? "1" : "0");
}

static int read_alias(const char *chip, char *alias, size_t alias_size)
{
    char path[PATH_MAX];
    FILE *fp;
    char line[256];

    snprintf(path, sizeof(path), "%s/device/uevent", chip);
    fp = fopen(path, "r");
    if (!fp) {
        return -1;
    }
    while (fgets(line, sizeof(line), fp)) {
        if (strncmp(line, "OF_ALIAS_0=", 11) == 0) {
            char *value = line + 11;
            value[strcspn(value, "\r\n")] = '\0';
            size_t length = strlen(value);
            if (length >= alias_size) {
                length = alias_size - 1;
            }
            memcpy(alias, value, length);
            alias[length] = '\0';
            fclose(fp);
            return 0;
        }
    }
    fclose(fp);
    return -1;
}

static int find_pwm_chip(int group, char *chip, size_t chip_size)
{
    DIR *dir = opendir("/sys/class/pwm");
    struct dirent *entry;
    char wanted[32];

    if (!dir) {
        return -1;
    }
    snprintf(wanted, sizeof(wanted), "pwm%d", group);
    while ((entry = readdir(dir))) {
        char candidate[PATH_MAX];
        char alias[64];

        if (strncmp(entry->d_name, "pwmchip", 7) != 0) {
            continue;
        }
        snprintf(candidate, sizeof(candidate), "/sys/class/pwm/%s", entry->d_name);
        if (read_alias(candidate, alias, sizeof(alias)) == 0 &&
            strcmp(alias, wanted) == 0) {
            size_t length = strlen(candidate);
            if (length >= chip_size) {
                closedir(dir);
                return -1;
            }
            memcpy(chip, candidate, length + 1);
            closedir(dir);
            return 0;
        }
    }
    closedir(dir);
    return -1;
}

static int wait_for_path(const char *path)
{
    for (int i = 0; i < 100; i++) {
        if (access(path, F_OK) == 0) {
            return 0;
        }
        usleep(10000);
    }
    return -1;
}

static int prepare_hardware(hardware_channel_t *hw, int bcm)
{
    char export_path[PATH_MAX];
    char channel_text[16];
    char pwm_path[PATH_MAX];

    memset(hw, 0, sizeof(*hw));
    hw->bcm = bcm;
    if (!hardware_route(bcm, &hw->group, &hw->channel)) {
        return -1;
    }
    if (find_pwm_chip(hw->group, hw->chip, sizeof(hw->chip)) < 0) {
        return -1;
    }

    snprintf(pwm_path, sizeof(pwm_path), "%s/pwm%d", hw->chip, hw->channel);
    if (access(pwm_path, F_OK) != 0) {
        snprintf(export_path, sizeof(export_path), "%s/export", hw->chip);
        snprintf(channel_text, sizeof(channel_text), "%d", hw->channel);
        if (write_text(export_path, channel_text) < 0 && errno != EBUSY) {
            return -1;
        }
        if (wait_for_path(pwm_path) < 0) {
            return -1;
        }
    }
    hw->exported = true;
    return 0;
}

static int hardware_enable(hardware_channel_t *hw, long period_ns, long duty_ns)
{
    char path[PATH_MAX];
    char value[64];

    if (!hw->exported) {
        return -1;
    }
    if (duty_ns < 0) duty_ns = 0;
    if (duty_ns > period_ns) duty_ns = period_ns;

    snprintf(path, sizeof(path), "%s/pwm%d/enable", hw->chip, hw->channel);
    if (hw->enabled && hw->period_ns != period_ns) {
        write_text(path, "0");
        hw->enabled = false;
    }

    /*
     * Lower duty first: sysfs rejects a new period below the current duty.
     */
    snprintf(path, sizeof(path), "%s/pwm%d/duty_cycle", hw->chip, hw->channel);
    write_text(path, "0");

    snprintf(path, sizeof(path), "%s/pwm%d/period", hw->chip, hw->channel);
    snprintf(value, sizeof(value), "%ld", period_ns);
    if (write_text(path, value) < 0) {
        return -1;
    }

    snprintf(path, sizeof(path), "%s/pwm%d/duty_cycle", hw->chip, hw->channel);
    snprintf(value, sizeof(value), "%ld", duty_ns);
    if (write_text(path, value) < 0) {
        return -1;
    }

    snprintf(path, sizeof(path), "%s/pwm%d/enable", hw->chip, hw->channel);
    if (!hw->enabled && write_text(path, "1") < 0) {
        return -1;
    }
    hw->enabled = true;
    hw->period_ns = period_ns;
    return 0;
}

static hardware_channel_t hardware_channels[] = {
    {.bcm = 5}, {.bcm = 6}, {.bcm = 8}, {.bcm = 26},
};

static hardware_channel_t *get_hardware(int bcm)
{
    for (size_t i = 0; i < sizeof(hardware_channels) / sizeof(hardware_channels[0]); i++) {
        hardware_channel_t *hw = &hardware_channels[i];
        if (hw->bcm != bcm) {
            continue;
        }
        if (!hw->exported && prepare_hardware(hw, bcm) < 0) {
            return NULL;
        }
        return hw;
    }
    return NULL;
}

static int set_out(int bcm, int value)
{
    hardware_channel_t *hw;
    int physical;

    if (bcm == 13) {
        return set_left_ir(value);
    }

    if (hardware_route(bcm, &(int){0}, &(int){0})) {
        hw = get_hardware(bcm);
        if (!hw) return -1;
        long period = hw->period_ns > 0 ? hw->period_ns : MOTOR_PERIOD_NS;
        return hardware_enable(hw, period, value ? period : 0);
    }

    for (int i = 0; i < soft_count; i++) {
        soft_channel_t *ch = &soft_channels[i];
        if (ch->bcm != bcm) continue;
        pthread_mutex_lock(&ch->lock);
        ch->value = ch->mode == SOFT_MOTOR ? (value ? 255 : 0) : 0;
        pthread_mutex_unlock(&ch->lock);
        return 0;
    }

    physical = bcm_to_physical(bcm);
    if (physical < 0) return -1;
    pinMode(physical, OUTPUT);
    digitalWrite(physical, value ? HIGH : LOW);
    return 0;
}

static int set_pwm(int bcm, int duty)
{
    int group;
    int channel;

    duty = duty < 0 ? 0 : duty;
    duty = duty > 255 ? 255 : duty;
    if (hardware_route(bcm, &group, &channel)) {
        hardware_channel_t *hw = get_hardware(bcm);
        if (!hw) return -1;
        long period = hw->period_ns > 0 ? hw->period_ns : MOTOR_PERIOD_NS;
        return hardware_enable(hw, period, period * (long)duty / 255L);
    }

    soft_channel_t *ch = get_soft_channel(bcm, SOFT_MOTOR);
    if (!ch) return -1;
    pthread_mutex_lock(&ch->lock);
    ch->value = duty;
    pthread_mutex_unlock(&ch->lock);
    return 0;
}

static int set_freq(int bcm, int hz)
{
    int group;
    int channel;
    long period_ns;

    if (hz < 1) {
        hz = 1;
    }
    if (hz > 20000) {
        hz = 20000;
    }
    period_ns = 1000000000L / hz;

    if (hardware_route(bcm, &group, &channel)) {
        hardware_channel_t *hw = get_hardware(bcm);
        if (!hw) return -1;
        hw->period_ns = period_ns;
        if (hw->enabled) {
            long high = hw->period_ns; /* keep prior duty roughly full if unknown */
            (void)high;
            /* Re-apply with new period at 0 duty until next pwmWrite. */
            return hardware_enable(hw, period_ns, 0);
        }
        return 0;
    }

    soft_channel_t *ch = get_soft_channel(bcm, SOFT_MOTOR);
    if (!ch) return -1;
    pthread_mutex_lock(&ch->lock);
    ch->period_ns = period_ns;
    pthread_mutex_unlock(&ch->lock);
    return 0;
}

static int set_mode(int bcm, int input)
{
    int physical = bcm_to_physical(bcm);

    if (bcm == 13) {
        /* Left IR via sysfs only supports driven output. */
        return input ? -1 : 0;
    }
    if (physical < 0) {
        return -1;
    }

    if (input) {
        pinMode(physical, INPUT);
    } else {
        pinMode(physical, OUTPUT);
        digitalWrite(physical, LOW);
    }
    return 0;
}

static int do_read(int bcm)
{
    int physical = bcm_to_physical(bcm);

    if (bcm == 13) {
        int fd = open("/sys/class/gpio/gpio357/value", O_RDONLY);
        char c = '0';
        if (fd < 0) {
            return -1;
        }
        if (read(fd, &c, 1) != 1) {
            close(fd);
            return -1;
        }
        close(fd);
        return c == '1' ? 1 : 0;
    }
    if (physical < 0) {
        return -1;
    }
    return digitalRead(physical) ? 1 : 0;
}

static int set_servo(int bcm, int pulse_us)
{
    int group;
    int channel;
    int cur_target;

    /* 0 = release / limp; otherwise clamp to softPWM.cpp envelope. */
    if (pulse_us < 0) {
        pulse_us = 0;
    } else if (pulse_us > 0) {
        if (pulse_us < PULSE_MIN_US) {
            pulse_us = PULSE_MIN_US;
        }
        if (pulse_us > PULSE_MAX_US) {
            pulse_us = PULSE_MAX_US;
        }
    }

    if (hardware_route(bcm, &group, &channel)) {
        hardware_channel_t *hw = get_hardware(bcm);
        if (!hw) return -1;
        return hardware_enable(hw, SERVO_PERIOD_NS, (long)pulse_us * 1000L);
    }

    soft_channel_t *ch = get_soft_channel(bcm, SOFT_SERVO);
    if (!ch) return -1;
    pthread_mutex_lock(&ch->lock);
    cur_target = ch->target;
    /* Drop identical / near-identical refreshes — snap, no slew/hold. */
    if (pulse_us != 0 && cur_target != 0 &&
        abs(pulse_us - cur_target) < servo_cmd_hyst_us) {
        pthread_mutex_unlock(&ch->lock);
        return 0;
    }
    ch->target = pulse_us;
    ch->last_change_ns = mono_ns();
    pthread_mutex_unlock(&ch->lock);
    return 0;
}

static void handle_command(const char *line, FILE *reply)
{
    char command[16];
    char arg[16];
    int bcm = 0;
    int value = 0;
    int rc = -1;
    int n;

    pthread_mutex_lock(&cmd_lock);

    if (sscanf(line, "%15s", command) != 1) {
        if (reply)
            fprintf(reply, "err invalid\n");
        pthread_mutex_unlock(&cmd_lock);
        return;
    }
    if (strcmp(command, "ping") == 0) {
        if (reply)
            fprintf(reply, "ok\n");
        pthread_mutex_unlock(&cmd_lock);
        return;
    }

    if (strcmp(command, "read") == 0) {
        if (sscanf(line, "%15s %d", command, &bcm) != 2) {
            if (reply)
                fprintf(reply, "err invalid\n");
            pthread_mutex_unlock(&cmd_lock);
            return;
        }
        rc = do_read(bcm);
        if (reply) {
            if (rc < 0)
                fprintf(reply, "err read bcm=%d errno=%d\n", bcm, errno);
            else
                fprintf(reply, "val %d\n", rc);
        }
        pthread_mutex_unlock(&cmd_lock);
        return;
    }

    if (strcmp(command, "mode") == 0) {
        if (sscanf(line, "%15s %d %15s", command, &bcm, arg) != 3) {
            if (reply)
                fprintf(reply, "err invalid\n");
            pthread_mutex_unlock(&cmd_lock);
            return;
        }
        value = (strcmp(arg, "in") == 0 || strcmp(arg, "1") == 0 ||
                 strcmp(arg, "input") == 0)
                    ? 1
                    : 0;
        rc = set_mode(bcm, value);
        if (reply) {
            if (rc == 0)
                fprintf(reply, "ok\n");
            else
                fprintf(reply, "err mode bcm=%d errno=%d\n", bcm, errno);
        }
        pthread_mutex_unlock(&cmd_lock);
        return;
    }

    n = sscanf(line, "%15s %d %d", command, &bcm, &value);
    if (n != 3) {
        if (reply)
            fprintf(reply, "err invalid\n");
        pthread_mutex_unlock(&cmd_lock);
        return;
    }

    if (strcmp(command, "out") == 0) {
        rc = set_out(bcm, value);
    } else if (strcmp(command, "pwm") == 0) {
        rc = set_pwm(bcm, value);
    } else if (strcmp(command, "servo") == 0) {
        rc = set_servo(bcm, value);
    } else if (strcmp(command, "freq") == 0) {
        rc = set_freq(bcm, value);
    } else {
        if (reply)
            fprintf(reply, "err unknown %s\n", command);
        pthread_mutex_unlock(&cmd_lock);
        return;
    }

    if (reply) {
        if (rc == 0)
            fprintf(reply, "ok\n");
        else
            fprintf(reply, "err %s bcm=%d errno=%d\n", command, bcm, errno);
    }
    pthread_mutex_unlock(&cmd_lock);
}

static void *gpio_sock_loop(void *arg)
{
    (void)arg;
    while (!stopping) {
        struct pollfd pfd = { .fd = gpio_sock_lfd, .events = POLLIN };
        if (gpio_sock_lfd < 0)
            break;
        if (poll(&pfd, 1, 250) <= 0)
            continue;
        int cfd = accept(gpio_sock_lfd, NULL, NULL);
        if (cfd < 0)
            continue;
        FILE *f = fdopen(cfd, "r+");
        if (!f) {
            close(cfd);
            continue;
        }
        char line[256];
        while (!stopping && fgets(line, sizeof(line), f))
            handle_command(line, NULL);
        fclose(f);
    }
    return NULL;
}

static int start_gpio_sock(void)
{
    struct sockaddr_un addr;
    unlink(gpio_sock_path);
    gpio_sock_lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (gpio_sock_lfd < 0)
        return -1;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, gpio_sock_path, sizeof(addr.sun_path) - 1);
    if (bind(gpio_sock_lfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(gpio_sock_lfd);
        gpio_sock_lfd = -1;
        return -1;
    }
    chmod(gpio_sock_path, 0666);
    if (listen(gpio_sock_lfd, 4) < 0) {
        close(gpio_sock_lfd);
        gpio_sock_lfd = -1;
        return -1;
    }
    if (pthread_create(&gpio_sock_thread, NULL, gpio_sock_loop, NULL) != 0) {
        close(gpio_sock_lfd);
        gpio_sock_lfd = -1;
        return -1;
    }
    gpio_sock_thread_running = true;
    fprintf(stderr, "rdk-gpio-helper local socket %s\n", gpio_sock_path);
    return 0;
}

static void cleanup(void)
{
    stopping = 1;
    if (gpio_sock_lfd >= 0) {
        shutdown(gpio_sock_lfd, SHUT_RDWR);
        close(gpio_sock_lfd);
        gpio_sock_lfd = -1;
    }
    unlink(gpio_sock_path);
    if (gpio_sock_thread_running) {
        pthread_join(gpio_sock_thread, NULL);
        gpio_sock_thread_running = false;
    }
    if (servo_thread_running) {
        pthread_join(servo_thread, NULL);
        servo_thread_running = false;
    }
    for (int i = 0; i < soft_count; i++) {
        if (soft_channels[i].running &&
            soft_channels[i].mode == SOFT_MOTOR) {
            pthread_join(soft_channels[i].thread, NULL);
        }
        digitalWrite(soft_channels[i].physical, LOW);
    }
    for (size_t i = 0; i < sizeof(hardware_channels) / sizeof(hardware_channels[0]); i++) {
        hardware_channel_t *hw = &hardware_channels[i];
        if (hw->enabled) {
            char path[PATH_MAX];
            snprintf(path, sizeof(path), "%s/pwm%d/enable", hw->chip, hw->channel);
            write_text(path, "0");
        }
    }
    if (left_ir_prepared) {
        write_text("/sys/class/gpio/gpio357/value", "0");
    }
}

static void handle_signal(int signal_number)
{
    (void)signal_number;
    stopping = 1;
}

int main(void)
{
    char line[256];
    const char *hardware_env;
    const char *env;

    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);
    setvbuf(stdout, NULL, _IOLBF, 0);
    setvbuf(stderr, NULL, _IOLBF, 0);

    if (wiringPiSetupPhys() < 0) {
        fprintf(stderr, "wiringPiSetupPhys failed\n");
        return 1;
    }

    ncpus = (int)sysconf(_SC_NPROCESSORS_ONLN);
    if (ncpus < 1) {
        ncpus = 1;
    }

    hardware_env = getenv("VIGI_GPIO_HARDWARE_PWM");
    hardware_pwm_enabled =
        hardware_env != NULL && strcmp(hardware_env, "1") == 0;

    env = getenv("VIGI_SERVO_HYST_US");
    if (env && *env) {
        servo_cmd_hyst_us = atoi(env);
        if (servo_cmd_hyst_us < 0) {
            servo_cmd_hyst_us = 0;
        }
    }
    env = getenv("VIGI_SERVO_CPU_BASE");
    if (env && *env) {
        servo_cpu_base = atoi(env);
    }
    env = getenv("VIGI_SERVO_IDLE_DETACH_MS");
    if (env && *env) {
        servo_idle_detach_ms = atoi(env);
        if (servo_idle_detach_ms < 0) {
            servo_idle_detach_ms = 0;
        }
    }

    printf("rdk-gpio-helper ready backend=wiringpi-c hardware-pwm=%s "
           "servo=softPWM-engine hz=%d pulse=%d..%d cmd_hyst=%d "
           "ncpus=%d cpu=%d idle_detach_ms=%d\n",
           hardware_pwm_enabled ? "on" : "off", SERVO_HZ, PULSE_MIN_US,
           PULSE_MAX_US, servo_cmd_hyst_us, ncpus, servo_engine_cpu(),
           servo_idle_detach_ms);

    if (start_gpio_sock() != 0)
        fprintf(stderr, "rdk-gpio-helper: local socket unavailable\n");

    while (!stopping && fgets(line, sizeof(line), stdin))
        handle_command(line, stdout);

    cleanup();
    return 0;
}
