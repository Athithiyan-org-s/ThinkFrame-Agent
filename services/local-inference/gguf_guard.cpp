// Validate the exact operator-approved model before starting native inference.
// No model is downloaded and no caller controls the path.
#include <openssl/evp.h>
#include <array>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>

int main(int argc, char **argv) {
    if (argc != 2 && argc != 3) return 2;
    const std::string expected(argv[1]);
    if (expected.size() != 64) return 2;
    for (unsigned char ch : expected)
        if (!std::isdigit(ch) && !(ch >= 'a' && ch <= 'f')) return 2;
    std::filesystem::path path("/models/model.gguf");
    if (argc == 3) {
        const std::string name(argv[2]);
        if (name.size() < 6 || name.size() > 160 || !name.ends_with(".gguf") ||
            name[0] == '.' || name.find_first_not_of(
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-") != std::string::npos)
            return 2;
        path = std::filesystem::path("/models/pool") / name;
    }
    std::error_code ec;
    const auto status = std::filesystem::symlink_status(path, ec);
    if (ec || !std::filesystem::is_regular_file(status)) return 3;
    const auto size = std::filesystem::file_size(path, ec);
    if (ec || size < 16 || size > 32ULL * 1024 * 1024 * 1024) return 3;
    std::ifstream file(path, std::ios::binary);
    std::array<char, 4> magic{};
    file.read(magic.data(), magic.size());
    if (!file || std::string(magic.data(), magic.size()) != "GGUF") return 3;
    file.clear(); file.seekg(0);
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> ctx(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    if (!ctx || EVP_DigestInit_ex(ctx.get(), EVP_sha256(), nullptr) != 1) return 4;
    std::array<char, 65536> buffer{};
    while (file) {
        file.read(buffer.data(), buffer.size());
        if (file.gcount() && EVP_DigestUpdate(ctx.get(), buffer.data(), static_cast<size_t>(file.gcount())) != 1) return 4;
    }
    if (!file.eof()) return 4;
    std::array<unsigned char, EVP_MAX_MD_SIZE> digest{};
    unsigned int length = 0;
    if (EVP_DigestFinal_ex(ctx.get(), digest.data(), &length) != 1 || length != 32) return 4;
    std::ostringstream output;
    for (unsigned i = 0; i < length; ++i)
        output << std::hex << std::setw(2) << std::setfill('0') << static_cast<unsigned>(digest[i]);
    if (output.str() != expected) {
        std::cerr << "Model integrity mismatch\n";
        return 5;
    }
    return 0;
}
