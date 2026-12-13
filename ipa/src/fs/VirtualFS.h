#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericVFSItem : NSObject

@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, assign) BOOL isDirectory;
@property (nonatomic, assign) uint64_t size;
@property (nonatomic, assign) BOOL autoexecEnabled;

@end

@interface AethericVirtualFS : NSObject

+ (instancetype)shared;

- (NSString *)rootDirectory;
- (NSString *)scriptsDirectory;
- (NSString *)autoexecDirectory;
- (NSString *)workspaceDirectory;

- (nullable NSString *)resolveWorkspacePath:(NSString *)relativePath;
- (nullable NSString *)resolveRootPath:(NSString *)relativePath;

- (BOOL)isFileAtWorkspacePath:(NSString *)relativePath;
- (BOOL)isFolderAtWorkspacePath:(NSString *)relativePath;
- (nullable NSData *)readWorkspaceFile:(NSString *)relativePath error:(NSError **)error;
- (BOOL)writeWorkspaceFile:(NSString *)relativePath data:(NSData *)data error:(NSError **)error;
- (BOOL)appendWorkspaceFile:(NSString *)relativePath data:(NSData *)data error:(NSError **)error;
- (BOOL)makeWorkspaceFolder:(NSString *)relativePath error:(NSError **)error;
- (BOOL)deleteWorkspaceFile:(NSString *)relativePath error:(NSError **)error;
- (BOOL)deleteWorkspaceFolder:(NSString *)relativePath error:(NSError **)error;
- (NSArray<NSString *> *)listWorkspacePath:(NSString *)relativePath;

- (NSArray<AethericVFSItem *> *)listItemsAtRelativeFolder:(NSString *)relativeFolder;
- (nullable NSString *)readTextAtRelativePath:(NSString *)relativePath;
- (BOOL)writeText:(NSString *)text atRelativePath:(NSString *)relativePath error:(NSError **)error;
- (BOOL)createFolderAtRelativePath:(NSString *)relativePath error:(NSError **)error;
- (BOOL)deleteAtRelativePath:(NSString *)relativePath error:(NSError **)error;
- (BOOL)renameRelativePath:(NSString *)relativePath toName:(NSString *)newName error:(NSError **)error;
- (BOOL)importFileFromURL:(NSURL *)sourceURL intoRelativeFolder:(NSString *)relativeFolder error:(NSError **)error;

- (BOOL)isAutoexecEnabledForRelativePath:(NSString *)relativePath;
- (void)setAutoexecEnabled:(BOOL)enabled forRelativePath:(NSString *)relativePath;
- (NSArray<NSString *> *)enabledAutoexecScriptPaths;

- (nullable NSString *)customAssetURLStringForWorkspacePath:(NSString *)relativePath;

@end

NS_ASSUME_NONNULL_END
