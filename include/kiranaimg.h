#ifndef KIRANAIMG_H
#define KIRANAIMG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

const char* kimg_version(void);

/* Image & RAW Context Handle */
void*       kimg_ctx_create(void);
void        kimg_ctx_destroy(void* ctx);
const char* kimg_ctx_last_error(void* ctx);

/* Bounded Single-Pass RAW/EXIF inspection -> returns JSON metadata string */
const char* kimg_probe_json(void* ctx, const char* path);
int64_t     kimg_probe_into(void* ctx, const char* path);
const char* kimg_probe_result(void* ctx);

/* Decode photo or RAW embedded preview into ctx active RGBA surface (auto-rotated + shrink-on-load) */
int64_t     kimg_decode(void* ctx, int64_t max_dim, const char* path);
int64_t     kimg_load_rgba(void* ctx, const uint8_t* rgba, size_t byte_len);
int64_t     kimg_set_dims(void* ctx, int64_t width, int64_t height);
int64_t     kimg_width(void* ctx);
int64_t     kimg_height(void* ctx);
int64_t     kimg_copy_rgba(void* ctx, uint8_t* out_rgba, size_t byte_len);

/* Aspect-preserving bilinear letterbox NCHW float32 tensor export for ONNX Runtime */
int64_t     kimg_to_tensor_f32(void* ctx, int64_t target_size, uint8_t* out_f32_bytes, size_t byte_len);

/* Perceptual Hashing, Focus & Scene Analysis */
int64_t     kimg_phash64(void* ctx);
int64_t     kimg_dhash64(void* ctx);
const char* kimg_phash_hex(void* ctx);
const char* kimg_dhash_hex(void* ctx);
int64_t     kimg_set_roi(void* ctx, int64_t packed_xy, int64_t packed_wh);
double      kimg_sharpness_roi(void* ctx, int64_t packed_roi_xywh);
const char* kimg_analyze_scene_json(void* ctx, int64_t iso_hint);
int64_t     kimg_histogram_u32(void* ctx, uint8_t* out_1024_u32_bytes, size_t byte_len);

/* Linear-Light Studio Color Grading, Subject/Background Masking, Skin Retouch, Deblur & 33^3 3D-LUT */
int64_t     kimg_set_subject_mask(void* ctx, const uint8_t* mask_u8, size_t byte_len);
int64_t     kimg_clear_subject_mask(void* ctx);
int64_t     kimg_apply_recipe_json(void* ctx, const char* recipe_json);
int64_t     kimg_apply_lut3d(void* ctx, const uint8_t* lut_f32_bytes, size_t byte_len);
int64_t     kimg_apply_look(void* ctx, int64_t strength_pct, const char* look_name);
int64_t     kimg_save_png(void* ctx, const char* path);
int64_t     kimg_save_jpg(void* ctx, int64_t quality, const char* path);

#ifdef __cplusplus
}
#endif

#endif /* KIRANAIMG_H */
