// ZB10S: детектор людей на NPU RK3562 для автокадрирования (Center Stage).
//
// Модель - официальная Rockchip yolov5s-640-640.rknn для RK3562
// (rknn-toolkit2/rknpu2/examples/rknn_yolov5_demo/model/RK3562).
// Готовых .rknn лиц (UltraFace/SCRFD/RetinaFace) под RK3562 Rockchip не
// публикует, а конвертация требует rknn-toolkit2 (Python <=3.12, x86/arm64
// Linux) - поэтому кадрируем по людям: "голова" = верх рамки человека.
//
// API для ctypes (zbcam-stream.py):
//   int  zbnpu_init(const char *model);                 0 - готово
//   int  zbnpu_detect(const uint8_t *rgb, int w, int h,
//                     float *out, int max);             число рамок
//        rgb - кадр RGB888 w x h (w<=640, h<=640), рамки в пикселях кадра:
//        out[i*5+0..4] = x0, y0, x1, y1, score (только класс "person").
//   void zbnpu_close(void);
//
// Сборка: gcc -O2 -shared -fPIC -o libzbnpu.so zbnpu.c -I. -lrknnrt -lm
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "rknn_api.h"

#define IN_W 640
#define IN_H 640
#define NCLS 80
#define PROP (NCLS + 5)
#define MAXB 64

static rknn_context ctx;
static int ready;
static uint8_t *inbuf;
static rknn_tensor_attr oattr[3];
static int n_out;

static const int STRIDES[3] = {8, 16, 32};
static const float ANCH[3][6] = {
    {10, 13, 16, 30, 33, 23},
    {30, 61, 62, 45, 59, 119},
    {116, 90, 156, 198, 373, 326},
};

int zbnpu_init(const char *model) {
    FILE *f = fopen(model, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    rewind(f);
    void *m = malloc(n);
    if (!m || fread(m, 1, n, f) != (size_t)n) {
        fclose(f);
        free(m);
        return -2;
    }
    fclose(f);
    int r = rknn_init(&ctx, m, n, 0, NULL);
    free(m);
    if (r) return -3;
    rknn_input_output_num io;
    rknn_query(ctx, RKNN_QUERY_IN_OUT_NUM, &io, sizeof io);
    n_out = io.n_output;
    if (n_out != 3) {
        rknn_destroy(ctx);
        return -4;
    }
    for (int i = 0; i < 3; i++) {
        memset(&oattr[i], 0, sizeof oattr[i]);
        oattr[i].index = i;
        rknn_query(ctx, RKNN_QUERY_OUTPUT_ATTR, &oattr[i], sizeof oattr[i]);
    }
    inbuf = malloc(IN_W * IN_H * 3);
    if (!inbuf) return -5;
    ready = 1;
    return 0;
}

void zbnpu_close(void) {
    if (ready) rknn_destroy(ctx);
    free(inbuf);
    inbuf = NULL;
    ready = 0;
}

static float iou(const float *a, const float *b) {
    float x0 = fmaxf(a[0], b[0]), y0 = fmaxf(a[1], b[1]);
    float x1 = fminf(a[2], b[2]), y1 = fminf(a[3], b[3]);
    float w = fmaxf(0, x1 - x0), h = fmaxf(0, y1 - y0);
    float in = w * h;
    float u = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - in;
    return u > 0 ? in / u : 0;
}

int zbnpu_detect(const uint8_t *rgb, int w, int h, float *out, int max) {
    if (!ready || w > IN_W || h > IN_H || w <= 0 || h <= 0) return -1;
    // letterbox: кадр по центру, поля серые (114), как при обучении yolov5
    int ox = (IN_W - w) / 2, oy = (IN_H - h) / 2;
    memset(inbuf, 114, IN_W * IN_H * 3);
    for (int y = 0; y < h; y++)
        memcpy(inbuf + ((y + oy) * IN_W + ox) * 3, rgb + y * w * 3, w * 3);

    rknn_input in;
    memset(&in, 0, sizeof in);
    in.index = 0;
    in.type = RKNN_TENSOR_UINT8;
    in.fmt = RKNN_TENSOR_NHWC;
    in.size = IN_W * IN_H * 3;
    in.buf = inbuf;
    if (rknn_inputs_set(ctx, 1, &in)) return -2;
    if (rknn_run(ctx, NULL)) return -3;
    rknn_output o[3];
    memset(o, 0, sizeof o);
    for (int i = 0; i < 3; i++) o[i].want_float = 0;  // int8 + ручная деквантизация
    if (rknn_outputs_get(ctx, 3, o, NULL)) return -4;

    float boxes[MAXB][5];
    int nb = 0;
    const float thr = 0.35f;
    for (int l = 0; l < 3; l++) {
        const int8_t *p = (const int8_t *)o[l].buf;
        int gs = IN_W / STRIDES[l];
        int hw = gs * gs;
        int32_t zp = oattr[l].zp;
        float sc = oattr[l].scale;
        // порог в квантованном виде - чтобы не деквантовать каждый элемент
        int qthr = (int)roundf(thr / sc) + zp;
        if (qthr > 127) qthr = 127;
        for (int a = 0; a < 3; a++) {
            const int8_t *base = p + (size_t)a * PROP * hw;  // NCHW: [a*85+c][y][x]
            for (int i = 0; i < gs; i++) {
                for (int j = 0; j < gs; j++) {
                    int idx = i * gs + j;
                    int8_t qo = base[4 * hw + idx];
                    if (qo < qthr) continue;
                    float obj = (qo - zp) * sc;
                    // класс "person" (0) должен быть самым вероятным
                    int8_t qp = base[5 * hw + idx];
                    int best = 1;
                    for (int c = 1; c < NCLS; c++)
                        if (base[(5 + c) * hw + idx] > qp) { best = 0; break; }
                    if (!best) continue;
                    float s = obj * ((qp - zp) * sc);
                    if (s < thr) continue;
                    float bx = ((base[0 * hw + idx] - zp) * sc) * 2.f - 0.5f;
                    float by = ((base[1 * hw + idx] - zp) * sc) * 2.f - 0.5f;
                    float bw = ((base[2 * hw + idx] - zp) * sc) * 2.f;
                    float bh = ((base[3 * hw + idx] - zp) * sc) * 2.f;
                    bw = bw * bw * ANCH[l][a * 2];
                    bh = bh * bh * ANCH[l][a * 2 + 1];
                    float cx = (bx + j) * STRIDES[l], cy = (by + i) * STRIDES[l];
                    if (nb < MAXB) {
                        boxes[nb][0] = cx - bw / 2 - ox;
                        boxes[nb][1] = cy - bh / 2 - oy;
                        boxes[nb][2] = cx + bw / 2 - ox;
                        boxes[nb][3] = cy + bh / 2 - oy;
                        boxes[nb][4] = s;
                        nb++;
                    }
                }
            }
        }
    }
    rknn_outputs_release(ctx, 3, o);

    // NMS: сортировка по убыванию уверенности, подавление IoU > 0.45
    for (int i = 0; i < nb; i++)
        for (int k = i + 1; k < nb; k++)
            if (boxes[k][4] > boxes[i][4]) {
                float t[5];
                memcpy(t, boxes[i], sizeof t);
                memcpy(boxes[i], boxes[k], sizeof t);
                memcpy(boxes[k], t, sizeof t);
            }
    int keep = 0;
    for (int i = 0; i < nb && keep < max; i++) {
        if (boxes[i][4] < 0) continue;
        for (int k = i + 1; k < nb; k++)
            if (boxes[k][4] >= 0 && iou(boxes[i], boxes[k]) > 0.45f) boxes[k][4] = -1;
        float *d = out + keep * 5;
        d[0] = fmaxf(0, boxes[i][0]);
        d[1] = fmaxf(0, boxes[i][1]);
        d[2] = fminf(w, boxes[i][2]);
        d[3] = fminf(h, boxes[i][3]);
        d[4] = boxes[i][4];
        keep++;
    }
    return keep;
}
