#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_FAILURE_STRINGS
#include "stb_image.h"

#define STBIW_WINDOWS_UTF8
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

unsigned char* kimg_stbi_load_mem(const unsigned char* data, int len, int* w, int* h, int* comp, int req_comp) {
    return stbi_load_from_memory(data, len, w, h, comp, req_comp);
}

void kimg_stbi_free(void* ptr) {
    stbi_image_free(ptr);
}

int kimg_stbi_write_png(const char* path, int w, int h, int comp, const void* data, int stride) {
    return stbi_write_png(path, w, h, comp, data, stride);
}

int kimg_stbi_write_jpg(const char* path, int w, int h, int comp, const void* data, int quality) {
    return stbi_write_jpg(path, w, h, comp, data, quality);
}
