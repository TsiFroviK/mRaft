#include "lz4.h"

int LZ4Unity_Compress(const char *src, char *dst, int srcSize, int dstCapacity)
{
    return LZ4_compress_default(src, dst, srcSize, dstCapacity);
}

int LZ4Unity_Decompress(const char *src, char *dst, int compressedSize, int dstCapacity)
{
    return LZ4_decompress_safe(src, dst, compressedSize, dstCapacity);
}

int LZ4Unity_CompressBound(int inputSize)
{
    return LZ4_compressBound(inputSize);
}
