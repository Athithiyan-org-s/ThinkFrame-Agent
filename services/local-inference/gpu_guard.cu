// Native CUDA admission: one explicitly visible device, approved minimum
// memory available before starting llama.cpp. Not a hard VRAM partition.
#include <cuda_runtime.h>
#include <charconv>
#include <cstddef>
#include <cstring>
#include <cstdlib>
#include <string>
#include <iostream>
int main(int argc,char** argv) {
    const bool sample=argc==3 && std::string(argv[2])=="--sample";
    if(argc!=2 && !sample) return 2;
    unsigned long long mib=0;
    const char* last=argv[1]+std::strlen(argv[1]);
    auto [end,ec]=std::from_chars(argv[1],last,mib);
    if(ec!=std::errc{} || end!=last || mib<(sample?64:512) || mib>131072) return 2;
    int count=0;
    if(cudaGetDeviceCount(&count)!=cudaSuccess || count!=1 || cudaSetDevice(0)!=cudaSuccess) return 3;
    cudaDeviceProp props{};
    if(cudaGetDeviceProperties(&props,0)!=cudaSuccess || props.major<7) return 3;
    const char* pin=std::getenv("THINKFRAME_GPU_UUID");
    if(sample && (!pin || !*pin)) return 3;
    if(pin && *pin) {
        static constexpr char digits[]="0123456789abcdef";
        std::string identity="GPU-";
        bool nonzero=false;
        for(int i=0;i<16;++i) {
            if(i==4 || i==6 || i==8 || i==10) identity.push_back('-');
            unsigned char byte=static_cast<unsigned char>(props.uuid.bytes[i]);
            nonzero |= byte!=0;
            identity.push_back(digits[byte>>4]);
            identity.push_back(digits[byte&15]);
        }
        if(!nonzero || identity!=pin) return 3;
    }
    size_t free_bytes=0,total_bytes=0;
    if(cudaMemGetInfo(&free_bytes,&total_bytes)!=cudaSuccess) return 3;
    if(sample) std::cout<<free_bytes<<std::endl;
    auto required=mib*1024ULL*1024ULL;
    if(required+256ULL*1024*1024>free_bytes || required>total_bytes) {
        std::cerr<<"Approved GPU capacity unavailable\n";
        return 4;
    }
    return 0;
}
