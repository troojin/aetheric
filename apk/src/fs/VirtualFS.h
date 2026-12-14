#pragma once

#include <string>
#include <vector>

class AethericVirtualFS {
public:
    static AethericVirtualFS &shared();

    void setRootPath(const std::string &path);
    std::string rootPath() const;
    std::string workspacePath() const;
    std::string autoexecPath() const;
    std::string scriptsPath() const;

    bool writeData(const std::string &data, const std::string &relPath, std::string *errorOut = nullptr);
    bool appendData(const std::string &data, const std::string &relPath, std::string *errorOut = nullptr);
    bool writeText(const std::string &text, const std::string &relPath, std::string *errorOut = nullptr);
    bool readData(const std::string &relPath, std::string &outData);
    std::string readText(const std::string &relPath);
    bool deleteFile(const std::string &relPath, std::string *errorOut = nullptr);
    bool isFile(const std::string &relPath);
    bool makeFolder(const std::string &relPath, std::string *errorOut = nullptr);
    bool isFolder(const std::string &relPath);
    bool deleteFolder(const std::string &relPath, std::string *errorOut = nullptr);
    std::vector<std::string> listFiles(const std::string &relPath);
    std::vector<std::string> enabledAutoexecScriptPaths();

private:
    AethericVirtualFS();
    std::string resolvePath(const std::string &relPath) const;
    void ensureDefaultStructure();
    std::string mRoot;
};
