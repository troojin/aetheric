#include "fs/VirtualFS.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <sstream>

namespace {

std::string normalizeRel(const std::string &raw) {
    std::string s = raw;
    std::replace(s.begin(), s.end(), '\\', '/');
    while (!s.empty() && s.front() == '/') {
        s.erase(s.begin());
    }
    std::vector<std::string> parts;
    std::stringstream ss(s);
    std::string item;
    while (std::getline(ss, item, '/')) {
        if (item.empty() || item == ".") {
            continue;
        }
        if (item == "..") {
            if (!parts.empty()) {
                parts.pop_back();
            }
            continue;
        }
        parts.push_back(item);
    }
    std::string out;
    for (size_t i = 0; i < parts.size(); i++) {
        if (i > 0) {
            out += '/';
        }
        out += parts[i];
    }
    return out;
}

bool mkdirRecursive(const std::string &path) {
    if (path.empty()) {
        return false;
    }
    std::string cur;
    for (size_t i = 0; i < path.size(); i++) {
        cur.push_back(path[i]);
        if (path[i] == '/' || i + 1 == path.size()) {
            if (cur.size() > 1) {
                mkdir(cur.c_str(), 0755);
            }
        }
    }
    struct stat st {};
    return stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

bool removeRecursive(const std::string &path) {
    struct stat st {};
    if (lstat(path.c_str(), &st) != 0) {
        return false;
    }
    if (!S_ISDIR(st.st_mode)) {
        return unlink(path.c_str()) == 0;
    }
    DIR *dir = opendir(path.c_str());
    if (!dir) {
        return false;
    }
    struct dirent *ent = nullptr;
    while ((ent = readdir(dir)) != nullptr) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        removeRecursive(path + "/" + ent->d_name);
    }
    closedir(dir);
    return rmdir(path.c_str()) == 0;
}

std::string detectInitialRootPath() {
    char cmd[256] = {};
    int fd = open("/proc/self/cmdline", O_RDONLY);
    if (fd >= 0) {
        ssize_t n = read(fd, cmd, sizeof(cmd) - 1);
        close(fd);
        if (n > 0) {
            cmd[n] = '\0';
            std::string pkg(cmd);
            size_t colon = pkg.find(':');
            if (colon != std::string::npos) pkg.resize(colon);
            if (!pkg.empty()) {
                std::string u0 = "/data/user/0/" + pkg + "/files";
                if (access(u0.c_str(), W_OK) == 0) return u0 + "/Aetheric";
                std::string dd = "/data/data/" + pkg + "/files";
                if (access(dd.c_str(), W_OK) == 0) return dd + "/Aetheric";
            }
        }
    }
    return "/data/data/com.troojin.aetheric.apk/files/Aetheric";
}

}

AethericVirtualFS &AethericVirtualFS::shared() {
    static AethericVirtualFS inst;
    return inst;
}

AethericVirtualFS::AethericVirtualFS() : mRoot(detectInitialRootPath()) {
    ensureDefaultStructure();
}

void AethericVirtualFS::setRootPath(const std::string &path) {
    if (!path.empty()) {
        mRoot = path;
        if (mRoot.back() == '/') {
            mRoot.pop_back();
        }
        ensureDefaultStructure();
    }
}

void AethericVirtualFS::ensureDefaultStructure() {
    mkdirRecursive(mRoot);
    mkdirRecursive(workspacePath());
    mkdirRecursive(autoexecPath());
    mkdirRecursive(scriptsPath());
}

std::string AethericVirtualFS::rootPath() const { return mRoot; }
std::string AethericVirtualFS::workspacePath() const { return mRoot + "/workspace"; }
std::string AethericVirtualFS::autoexecPath() const { return mRoot + "/autoexec"; }
std::string AethericVirtualFS::scriptsPath() const { return mRoot + "/scripts"; }

std::string AethericVirtualFS::resolvePath(const std::string &relPath) const {
    std::string norm = normalizeRel(relPath);
    return norm.empty() ? mRoot : (mRoot + "/" + norm);
}

bool AethericVirtualFS::writeData(const std::string &data, const std::string &relPath, std::string *errorOut) {
    std::string full = resolvePath(relPath);
    size_t slash = full.rfind('/');
    if (slash != std::string::npos) {
        mkdirRecursive(full.substr(0, slash));
    }
    FILE *f = fopen(full.c_str(), "wb");
    if (!f) {
        if (errorOut) *errorOut = strerror(errno);
        return false;
    }
    size_t written = data.empty() ? 0 : fwrite(data.data(), 1, data.size(), f);
    fclose(f);
    if (written != data.size()) {
        if (errorOut) *errorOut = "short write";
        return false;
    }
    return true;
}

bool AethericVirtualFS::appendData(const std::string &data, const std::string &relPath, std::string *errorOut) {
    std::string full = resolvePath(relPath);
    size_t slash = full.rfind('/');
    if (slash != std::string::npos) {
        mkdirRecursive(full.substr(0, slash));
    }
    FILE *f = fopen(full.c_str(), "ab");
    if (!f) {
        if (errorOut) *errorOut = strerror(errno);
        return false;
    }
    size_t written = data.empty() ? 0 : fwrite(data.data(), 1, data.size(), f);
    fclose(f);
    return written == data.size();
}

bool AethericVirtualFS::writeText(const std::string &text, const std::string &relPath, std::string *errorOut) {
    return writeData(text, relPath, errorOut);
}

bool AethericVirtualFS::readData(const std::string &relPath, std::string &outData) {
    outData.clear();
    std::string full = resolvePath(relPath);
    FILE *f = fopen(full.c_str(), "rb");
    if (!f) {
        return false;
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz > 0) {
        outData.resize(static_cast<size_t>(sz));
        size_t rd = fread(&outData[0], 1, static_cast<size_t>(sz), f);
        outData.resize(rd);
    }
    fclose(f);
    return true;
}

std::string AethericVirtualFS::readText(const std::string &relPath) {
    std::string out;
    readData(relPath, out);
    return out;
}

bool AethericVirtualFS::deleteFile(const std::string &relPath, std::string *errorOut) {
    std::string full = resolvePath(relPath);
    if (unlink(full.c_str()) != 0) {
        if (errorOut) *errorOut = strerror(errno);
        return false;
    }
    return true;
}

bool AethericVirtualFS::isFile(const std::string &relPath) {
    struct stat st {};
    return stat(resolvePath(relPath).c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

bool AethericVirtualFS::makeFolder(const std::string &relPath, std::string *errorOut) {
    if (mkdirRecursive(resolvePath(relPath))) {
        return true;
    }
    if (errorOut) *errorOut = strerror(errno);
    return false;
}

bool AethericVirtualFS::isFolder(const std::string &relPath) {
    struct stat st {};
    return stat(resolvePath(relPath).c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

bool AethericVirtualFS::deleteFolder(const std::string &relPath, std::string *errorOut) {
    if (removeRecursive(resolvePath(relPath))) {
        return true;
    }
    if (errorOut) *errorOut = strerror(errno);
    return false;
}

std::vector<std::string> AethericVirtualFS::listFiles(const std::string &relPath) {
    std::vector<std::string> out;
    std::string norm = normalizeRel(relPath);
    std::string full = resolvePath(relPath);
    DIR *dir = opendir(full.c_str());
    if (!dir) {
        return out;
    }
    struct dirent *ent = nullptr;
    while ((ent = readdir(dir)) != nullptr) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        out.push_back(norm.empty() ? std::string(ent->d_name) : (norm + "/" + ent->d_name));
    }
    closedir(dir);
    std::sort(out.begin(), out.end());
    return out;
}

std::vector<std::string> AethericVirtualFS::enabledAutoexecScriptPaths() {
    std::vector<std::string> out;
    for (const auto &entry : listFiles("autoexec")) {
        if (entry.size() > 4) {
            std::string ext = entry.substr(entry.size() - 4);
            if (ext == ".lua" || (entry.size() > 5 && entry.substr(entry.size() - 5) == ".luau")) {
                out.push_back(entry);
            }
        }
    }
    return out;
}
