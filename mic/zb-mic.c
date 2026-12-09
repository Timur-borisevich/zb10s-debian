/*
 * zb-mic — микрофон планшета ZB10S для Mac по USB (UAC2) с шумодавом RNNoise.
 * 09.12.2026, заменяет zb-mic-uac2.sh + zb-mic-demand.sh + zb-mic-guard.timer +
 * pw-loopback + сторожевой pw-cat.
 *
 * Как работает:
 *   * Простой: процесс спит в poll() на событиях ALSA-контрола "Playback Rate"
 *     карты UAC2Gadget.  Ядро (u_audio) меняет этот контрол, когда Mac открывает
 *     или закрывает микрофон.  Ни опроса, ни открытого звукового тракта —
 *     микрофон rk817 НЕ захватывается, CPU = 0.
 *   * Mac открыл микрофон (rate > 0): открываем rk817 (hw, 48 кГц, 2 канала,
 *     живой микрофон в левом канале при SDIx1) и UAC2 (hw, 48 кГц, моно),
 *     кадры по 10 мс (480 отсчётов) идут через RNNoise -> мягкий шумовой
 *     гейт по VAD -> усиление -> Mac.
 *   * Mac закрыл микрофон (rate = 0): тракт закрывается, снова сон.
 *   * Гаджет пропал (перепривязка UDC) — ждём появления карты через inotify
 *     на /dev/snd (тоже без опроса).
 *
 * PipeWire карту UAC2Gadget не трогает (правило WirePlumber
 * 51-zb-uac2-disable.conf), поэтому акустической петли «мик -> динамик» быть
 * не может: в rk817 мы ничего не пишем.
 *
 * Настройки (/etc/zb10s/mic.conf, читаются при каждом открытии микрофона):
 *   rnnoise=1        шумодав вкл/выкл
 *   gain_db=-3       цифровое усиление после шумодава
 *   gate=1           мягкий гейт по VAD RNNoise (давит остаточный шум в паузах)
 *
 * Сборка: gcc -O2 -o zb-mic zb-mic.c -lasound -lrnnoise -lm -lpthread
 */
#include <alsa/asoundlib.h>
#include <errno.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <rnnoise.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <time.h>
#include <unistd.h>

#define RATE 48000
#define FRAME 480 /* 10 мс — размер кадра RNNoise */
#define UAC_CARD "hw:UAC2Gadget"
#define MIC_PCM "hw:rockchiprk817,0"
#define CONF "/etc/zb10s/mic.conf"

static volatile int stream_on = 0;
static volatile int quit_flag = 0;
static pthread_t stream_thr;
static int thr_running = 0;

static void logf_(const char *fmt, ...) {
    va_list ap;
    time_t t = time(NULL);
    char ts[16];
    strftime(ts, sizeof ts, "%H:%M:%S", localtime(&t));
    printf("%s ", ts);
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    printf("\n");
    fflush(stdout);
}

struct conf { int rnnoise; double gain_db; int gate; };

static struct conf read_conf(void) {
    struct conf c = { 1, -3.0, 1 };
    FILE *f = fopen(CONF, "r");
    if (!f) return c;
    char line[128];
    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#') continue;
        sscanf(line, "rnnoise=%d", &c.rnnoise);
        sscanf(line, "gain_db=%lf", &c.gain_db);
        sscanf(line, "gate=%d", &c.gate);
    }
    fclose(f);
    return c;
}

/* Маршрут захвата rk817: встроенный микрофон, линия SDIx1, умеренное
 * аналоговое усиление (MIC Boost 2 = 20 dB клиппинга не даёт). */
static void set_mixer(void) {
    int rc = system("amixer -q -c rockchiprk817 cset name='Capture MIC Path' 'Main Mic';"
                    "amixer -q -c rockchiprk817 sset 'SAI0 Receive SDIx Select' SDIx1;"
                    "amixer -q -c rockchiprk817 sset 'Main Mic' on;"
                    "amixer -q -c rockchiprk817 sset 'MIC Boost Gain' 2,2;"
                    "amixer -q -c rockchiprk817 sset 'ADC PGA Gain' 15,15;"
                    "amixer -q -c UAC2Gadget sset PCM 100% >/dev/null 2>&1");
    (void)rc;
}

static int open_pcm(snd_pcm_t **pcm, const char *name, snd_pcm_stream_t dir, int ch) {
    int err = snd_pcm_open(pcm, name, dir, 0);
    if (err < 0) return err;
    snd_pcm_hw_params_t *hw;
    snd_pcm_hw_params_alloca(&hw);
    snd_pcm_hw_params_any(*pcm, hw);
    snd_pcm_hw_params_set_access(*pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED);
    snd_pcm_hw_params_set_format(*pcm, hw, SND_PCM_FORMAT_S16_LE);
    snd_pcm_hw_params_set_channels(*pcm, hw, ch);
    unsigned rate = RATE;
    snd_pcm_hw_params_set_rate_near(*pcm, hw, &rate, 0);
    snd_pcm_uframes_t period = FRAME, buffer = FRAME * 4;
    snd_pcm_hw_params_set_period_size_near(*pcm, hw, &period, 0);
    snd_pcm_hw_params_set_buffer_size_near(*pcm, hw, &buffer);
    if ((err = snd_pcm_hw_params(*pcm, hw)) < 0) {
        snd_pcm_close(*pcm);
        *pcm = NULL;
        return err;
    }
    if (rate != RATE) logf_("%s: частота %u вместо %d", name, rate, RATE);
    return 0;
}

static void *stream_main(void *arg) {
    (void)arg;
    struct conf c = read_conf();
    snd_pcm_t *cap = NULL, *out = NULL;
    int err;
    set_mixer();
    const char *outname = getenv("ZB_MIC_OUT") ? getenv("ZB_MIC_OUT") : UAC_CARD;
    if ((err = open_pcm(&out, outname, SND_PCM_STREAM_PLAYBACK, 1)) < 0) {
        logf_("UAC2 не открылся: %s", snd_strerror(err));
        goto done;
    }
    if ((err = open_pcm(&cap, MIC_PCM, SND_PCM_STREAM_CAPTURE, 2)) < 0) {
        logf_("rk817 занят/недоступен (%s) — пробую через PipeWire", snd_strerror(err));
        if ((err = open_pcm(&cap, "pipewire", SND_PCM_STREAM_CAPTURE, 2)) < 0) {
            logf_("микрофон не открылся: %s", snd_strerror(err));
            goto done;
        }
    }
    DenoiseState *st = c.rnnoise ? rnnoise_create(NULL) : NULL;
    const double gain = pow(10.0, c.gain_db / 20.0);
    logf_("Mac забрал микрофон: тракт открыт (RNNoise %s, усиление %.1f dB, гейт %s)",
          st ? "вкл" : "выкл", c.gain_db, c.gate ? "вкл" : "выкл");

    short in[FRAME * 2], o[FRAME];
    float f[FRAME];
    double g = 1.0;      /* текущее усиление гейта */
    int hold = 0;        /* кадров удержания после речи */
    long frames = 0;
    double vad_sum = 0, e_in = 0, e_out = 0;
    /* тишина в буфер UAC2, чтобы хост сразу получал поток */
    memset(o, 0, sizeof o);
    snd_pcm_writei(out, o, FRAME);
    snd_pcm_writei(out, o, FRAME);

    while (stream_on && !quit_flag) {
        snd_pcm_sframes_t n = snd_pcm_readi(cap, in, FRAME);
        if (n < 0) {
            if (snd_pcm_recover(cap, (int)n, 1) < 0) { logf_("захват: %s", snd_strerror((int)n)); break; }
            continue;
        }
        if (n < FRAME) continue;
        for (int i = 0; i < FRAME; i++) { f[i] = (float)in[2 * i]; e_in += (double)f[i] * f[i]; } /* левый канал */
        float vad = 1.0f;
        if (st) vad = rnnoise_process_frame(st, f, f);
        vad_sum += vad;
        if (c.gate && st) {
            if (vad > 0.5f) hold = 40;           /* 400 мс удержания */
            else if (hold > 0) hold--;
            double target = (hold > 0 || vad > 0.2f) ? 1.0 : 0.1;   /* -20 dB в паузах */
            double k = target > g ? 0.5 : 0.08;                      /* быстрая атака, плавный спад */
            g += (target - g) * k;
        }
        for (int i = 0; i < FRAME; i++) {
            double v = f[i] * gain * g;
            if (v > 32767) v = 32767;
            if (v < -32768) v = -32768;
            o[i] = (short)lrint(v);
            e_out += v * v;
        }
        snd_pcm_sframes_t w = snd_pcm_writei(out, o, FRAME);
        if (w < 0 && snd_pcm_recover(out, (int)w, 1) < 0) { logf_("UAC2: %s", snd_strerror((int)w)); break; }
        frames++;
    }
    double nsm = frames ? (double)frames * FRAME : 1;
    logf_("микрофон закрыт: %ld кадров (%.0f с), средний VAD %.2f, RMS вход %.1f dBFS, выход %.1f dBFS",
          frames, frames / 100.0, frames ? vad_sum / frames : 0,
          10 * log10(e_in / nsm / (32768.0 * 32768.0) + 1e-12),
          10 * log10(e_out / nsm / (32768.0 * 32768.0) + 1e-12));
    if (st) rnnoise_destroy(st);
done:
    if (cap) snd_pcm_close(cap);
    if (out) { snd_pcm_drop(out); snd_pcm_close(out); }
    return NULL;
}

static void stop_stream(void) {
    if (!thr_running) return;
    stream_on = 0;
    pthread_join(stream_thr, NULL);
    thr_running = 0;
}

static void start_stream(void) {
    if (thr_running) return;
    stream_on = 1;
    thr_running = pthread_create(&stream_thr, NULL, stream_main, NULL) == 0;
}

/* Ждём появления карты UAC2Gadget (inotify на /dev/snd). */
static void wait_card(void) {
    if (snd_card_get_index("UAC2Gadget") >= 0) return;
    logf_("карты UAC2Gadget нет — жду гаджет");
    int fd = inotify_init1(IN_CLOEXEC);
    inotify_add_watch(fd, "/dev/snd", IN_CREATE | IN_ATTRIB);
    char buf[4096];
    while (!quit_flag) {
        snd_config_update_free_global();
        if (snd_card_get_index("UAC2Gadget") >= 0) break;
        if (read(fd, buf, sizeof buf) < 0 && errno != EINTR) sleep(2);
        usleep(300000); /* узлы появляются пачкой */
    }
    close(fd);
}

static long read_rate(snd_ctl_t *ctl, snd_ctl_elem_value_t *val) {
    if (snd_ctl_elem_read(ctl, val) < 0) return -1;
    return snd_ctl_elem_value_get_integer(val, 0);
}

static void on_sig(int s) { (void)s; quit_flag = 1; stream_on = 0; }

int main(void) {
    signal(SIGTERM, on_sig);
    signal(SIGINT, on_sig);
    if (getenv("ZB_MIC_TEST")) {        /* проверка тракта без Mac: ZB_MIC_OUT=null */
        stream_on = 1;
        alarm(atoi(getenv("ZB_MIC_TEST")));
        signal(SIGALRM, on_sig);
        stream_main(NULL);
        return 0;
    }
    logf_("zb-mic: старт (простой = 0%% CPU, ждём событие от Mac)");
    while (!quit_flag) {
        wait_card();
        if (quit_flag) break;
        snd_ctl_t *ctl;
        if (snd_ctl_open(&ctl, UAC_CARD, 0) < 0) { sleep(1); continue; }
        snd_ctl_elem_value_t *val;
        snd_ctl_elem_value_alloca(&val);
        snd_ctl_elem_value_set_interface(val, SND_CTL_ELEM_IFACE_PCM);
        snd_ctl_elem_value_set_name(val, "Playback Rate");
        snd_ctl_subscribe_events(ctl, 1);
        long rate = read_rate(ctl, val);
        logf_("гаджет на месте, Playback Rate = %ld", rate);
        if (rate > 0) start_stream();
        int nfds = snd_ctl_poll_descriptors_count(ctl);
        struct pollfd pfd[4];
        snd_ctl_poll_descriptors(ctl, pfd, nfds);
        while (!quit_flag) {
            int r = poll(pfd, nfds, -1);
            if (r < 0) { if (errno == EINTR) continue; break; }
            unsigned short rev;
            snd_ctl_poll_descriptors_revents(ctl, pfd, nfds, &rev);
            if (rev & (POLLERR | POLLHUP | POLLNVAL)) break;
            snd_ctl_event_t *ev;
            snd_ctl_event_alloca(&ev);
            int gone = 0;
            while (snd_ctl_read(ctl, ev) > 0) {
                if (snd_ctl_event_get_type(ev) != SND_CTL_EVENT_ELEM) continue;
                unsigned mask = snd_ctl_event_elem_get_mask(ev);
                if (mask == SND_CTL_EVENT_MASK_REMOVE) { gone = 1; break; }
                if (strcmp(snd_ctl_event_elem_get_name(ev), "Playback Rate") != 0) continue;
                rate = read_rate(ctl, val);
                if (rate > 0) start_stream(); else stop_stream();
            }
            if (gone) break;
        }
        stop_stream();
        snd_ctl_close(ctl);
        if (!quit_flag) { logf_("гаджет пропал — жду снова"); sleep(1); }
    }
    stop_stream();
    return 0;
}
