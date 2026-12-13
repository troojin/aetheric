#import "fs/VirtualFS.h"

static NSString *const kAutoexecDisabledKey = @"aetheric-vfs-autoexec-disabled";

@implementation AethericVFSItem
@end

@interface AethericVirtualFS ()
@property (nonatomic, copy) NSString *baseRoot;
@property (nonatomic, strong) NSMutableSet<NSString *> *disabledAutoexecSet;
@end

@implementation AethericVirtualFS

+ (instancetype)shared {
    static AethericVirtualFS *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AethericVirtualFS alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *docsDir = docs.firstObject ?: NSTemporaryDirectory();
        _baseRoot = [[docsDir stringByAppendingPathComponent:@"Aetheric"] stringByStandardizingPath];
        NSArray<NSString *> *savedDisabled = [[NSUserDefaults standardUserDefaults] arrayForKey:kAutoexecDisabledKey];
        _disabledAutoexecSet = savedDisabled ? [NSMutableSet setWithArray:savedDisabled] : [NSMutableSet set];
        [self ensureDefaultFolders];
    }
    return self;
}

- (void)ensureDefaultFolders {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:self.baseRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray<NSString *> *defaults = @[@"scripts", @"autoexec", @"workspace"];
    for (NSString *folder in defaults) {
        NSString *full = [self.baseRoot stringByAppendingPathComponent:folder];
        [fm createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:nil];
    }
}

- (NSString *)rootDirectory {
    return self.baseRoot;
}

- (NSString *)scriptsDirectory {
    return [self.baseRoot stringByAppendingPathComponent:@"scripts"];
}

- (NSString *)autoexecDirectory {
    return [self.baseRoot stringByAppendingPathComponent:@"autoexec"];
}

- (NSString *)workspaceDirectory {
    return [self.baseRoot stringByAppendingPathComponent:@"workspace"];
}

- (NSString *)sanitizeRelative:(NSString *)raw {
    if (!raw) {
        return @"";
    }
    NSString *norm = [raw stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    while ([norm hasPrefix:@"/"]) {
        norm = [norm substringFromIndex:1];
    }
    return norm;
}

- (nullable NSString *)resolvePath:(NSString *)relativePath underBase:(NSString *)base {
    NSString *clean = [self sanitizeRelative:relativePath];
    NSString *joined = clean.length > 0 ? [base stringByAppendingPathComponent:clean] : base;
    NSString *stdBase = [base stringByStandardizingPath];
    NSString *stdJoined = [joined stringByStandardizingPath];
    if ([stdJoined isEqualToString:stdBase]) {
        return stdJoined;
    }
    NSString *prefix = [stdBase hasSuffix:@"/"] ? stdBase : [stdBase stringByAppendingString:@"/"];
    if (![stdJoined hasPrefix:prefix]) {
        return nil;
    }
    return stdJoined;
}

- (nullable NSString *)resolveWorkspacePath:(NSString *)relativePath {
    return [self resolvePath:relativePath underBase:self.workspaceDirectory];
}

- (nullable NSString *)resolveRootPath:(NSString *)relativePath {
    return [self resolvePath:relativePath underBase:self.baseRoot];
}

- (BOOL)isFileAtWorkspacePath:(NSString *)relativePath {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        return NO;
    }
    BOOL isDir = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:full isDirectory:&isDir];
    return exists && !isDir;
}

- (BOOL)isFolderAtWorkspacePath:(NSString *)relativePath {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        return NO;
    }
    BOOL isDir = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:full isDirectory:&isDir];
    return exists && isDir;
}

- (nullable NSData *)readWorkspaceFile:(NSString *)relativePath error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid path"}];
        }
        return nil;
    }
    return [NSData dataWithContentsOfFile:full options:0 error:error];
}

- (BOOL)writeWorkspaceFile:(NSString *)relativePath data:(NSData *)data error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid path"}];
        }
        return NO;
    }
    NSString *parent = [full stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    return [data writeToFile:full options:NSDataWritingAtomic error:error];
}

- (BOOL)appendWorkspaceFile:(NSString *)relativePath data:(NSData *)data error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid path"}];
        }
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:full]) {
        return [self writeWorkspaceFile:relativePath data:data error:error];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForUpdatingAtPath:full];
    if (!fh) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Failed to open file"}];
        }
        return NO;
    }
    [fh seekToEndOfFile];
    [fh writeData:data];
    [fh closeFile];
    return YES;
}

- (BOOL)makeWorkspaceFolder:(NSString *)relativePath error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid path"}];
        }
        return NO;
    }
    return [[NSFileManager defaultManager] createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:error];
}

- (BOOL)deleteWorkspaceFile:(NSString *)relativePath error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full || ![self isFileAtWorkspacePath:relativePath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:3 userInfo:@{NSLocalizedDescriptionKey: @"File not found"}];
        }
        return NO;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:full error:error];
}

- (BOOL)deleteWorkspaceFolder:(NSString *)relativePath error:(NSError **)error {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full || [full isEqualToString:self.workspaceDirectory] || ![self isFolderAtWorkspacePath:relativePath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Folder not found"}];
        }
        return NO;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:full error:error];
}

- (NSArray<NSString *> *)listWorkspacePath:(NSString *)relativePath {
    NSString *full = [self resolveWorkspacePath:relativePath ?: @""];
    if (!full) {
        return @[];
    }
    NSArray<NSString *> *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:full error:nil];
    if (!entries) {
        return @[];
    }
    NSString *cleanPrefix = [self sanitizeRelative:relativePath ?: @""];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSString *entry in entries) {
        if (cleanPrefix.length > 0) {
            [out addObject:[cleanPrefix stringByAppendingPathComponent:entry]];
        } else {
            [out addObject:entry];
        }
    }
    return out;
}

- (BOOL)isProtectedRootFolder:(NSString *)relativePath {
    NSString *clean = [self sanitizeRelative:relativePath];
    return clean.length == 0 ||
           [clean isEqualToString:@"scripts"] ||
           [clean isEqualToString:@"autoexec"] ||
           [clean isEqualToString:@"workspace"];
}

- (NSArray<AethericVFSItem *> *)listItemsAtRelativeFolder:(NSString *)relativeFolder {
    [self ensureDefaultFolders];
    NSString *cleanFolder = [self sanitizeRelative:relativeFolder ?: @""];
    NSString *fullDir = [self resolveRootPath:cleanFolder];
    if (!fullDir) {
        return @[];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:fullDir error:nil];
    if (!names) {
        return @[];
    }

    NSMutableArray<AethericVFSItem *> *items = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) {
            continue;
        }
        if (cleanFolder.length == 0) {
            if (![name isEqualToString:@"scripts"] && ![name isEqualToString:@"autoexec"] && ![name isEqualToString:@"workspace"]) {
                continue;
            }
        }
        NSString *rel = cleanFolder.length > 0 ? [cleanFolder stringByAppendingPathComponent:name] : name;
        NSString *full = [fullDir stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        [fm fileExistsAtPath:full isDirectory:&isDir];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];

        AethericVFSItem *item = [[AethericVFSItem alloc] init];
        item.name = name;
        item.relativePath = rel;
        item.isDirectory = isDir;
        item.size = [attrs fileSize];
        item.autoexecEnabled = [self isAutoexecEnabledForRelativePath:rel];
        [items addObject:item];
    }

    [items sortUsingComparator:^NSComparisonResult(AethericVFSItem *a, AethericVFSItem *b) {
        if (a.isDirectory != b.isDirectory) {
            return a.isDirectory ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];

    return items;
}

- (nullable NSString *)readTextAtRelativePath:(NSString *)relativePath {
    NSString *full = [self resolveRootPath:relativePath];
    if (!full) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfFile:full];
    if (!data) {
        return nil;
    }
    NSString *str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!str) {
        str = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    }
    return str;
}

- (BOOL)writeText:(NSString *)text atRelativePath:(NSString *)relativePath error:(NSError **)error {
    NSString *full = [self resolveRootPath:relativePath];
    if (!full || [self isProtectedRootFolder:relativePath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid target path"}];
        }
        return NO;
    }
    NSString *parent = [full stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSData *data = [(text ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    return [data writeToFile:full options:NSDataWritingAtomic error:error];
}

- (BOOL)createFolderAtRelativePath:(NSString *)relativePath error:(NSError **)error {
    NSString *clean = [self sanitizeRelative:relativePath];
    if ([clean rangeOfString:@"/"].location == NSNotFound) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:5 userInfo:@{NSLocalizedDescriptionKey: @"Create folders inside scripts, autoexec, or workspace"}];
        }
        return NO;
    }
    NSString *full = [self resolveRootPath:clean];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid folder path"}];
        }
        return NO;
    }
    return [[NSFileManager defaultManager] createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:error];
}

- (BOOL)deleteAtRelativePath:(NSString *)relativePath error:(NSError **)error {
    if ([self isProtectedRootFolder:relativePath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:6 userInfo:@{NSLocalizedDescriptionKey: @"Default folders cannot be deleted"}];
        }
        return NO;
    }
    NSString *full = [self resolveRootPath:relativePath];
    if (!full) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid path"}];
        }
        return NO;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:full error:error];
}

- (BOOL)renameRelativePath:(NSString *)relativePath toName:(NSString *)newName error:(NSError **)error {
    if ([self isProtectedRootFolder:relativePath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:6 userInfo:@{NSLocalizedDescriptionKey: @"Default folders cannot be renamed"}];
        }
        return NO;
    }
    NSString *cleanNew = [[newName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if (cleanNew.length == 0 || [cleanNew isEqualToString:@"."] || [cleanNew isEqualToString:@".."]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AethericVFS" code:7 userInfo:@{NSLocalizedDescriptionKey: @"Invalid name"}];
        }
        return NO;
    }
    NSString *src = [self resolveRootPath:relativePath];
    if (!src) {
        return NO;
    }
    NSString *dst = [[src stringByDeletingLastPathComponent] stringByAppendingPathComponent:cleanNew];
    NSString *stdDst = [dst stringByStandardizingPath];
    if (![stdDst hasPrefix:[self.baseRoot stringByAppendingString:@"/"]]) {
        return NO;
    }
    BOOL ok = [[NSFileManager defaultManager] moveItemAtPath:src toPath:stdDst error:error];
    if (ok) {
        NSString *oldClean = [self sanitizeRelative:relativePath];
        NSString *newRel = [[oldClean stringByDeletingLastPathComponent] stringByAppendingPathComponent:cleanNew];
        if ([self.disabledAutoexecSet containsObject:oldClean]) {
            [self.disabledAutoexecSet removeObject:oldClean];
            [self.disabledAutoexecSet addObject:newRel];
            [self persistDisabledAutoexec];
        }
    }
    return ok;
}

- (BOOL)importFileFromURL:(NSURL *)sourceURL intoRelativeFolder:(NSString *)relativeFolder error:(NSError **)error {
    if (!sourceURL) {
        return NO;
    }
    NSString *cleanFolder = [self sanitizeRelative:relativeFolder ?: @"scripts"];
    if (cleanFolder.length == 0) {
        cleanFolder = @"scripts";
    }
    NSString *targetDir = [self resolveRootPath:cleanFolder];
    if (!targetDir) {
        return NO;
    }
    BOOL access = [sourceURL startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:sourceURL options:0 error:error];
    if (access) {
        [sourceURL stopAccessingSecurityScopedResource];
    }
    if (!data) {
        return NO;
    }
    NSString *fileName = sourceURL.lastPathComponent;
    if (fileName.length == 0) {
        fileName = @"imported.lua";
    }
    NSString *targetPath = [targetDir stringByAppendingPathComponent:fileName];
    return [data writeToFile:targetPath options:NSDataWritingAtomic error:error];
}

- (void)persistDisabledAutoexec {
    [[NSUserDefaults standardUserDefaults] setObject:self.disabledAutoexecSet.allObjects forKey:kAutoexecDisabledKey];
}

- (BOOL)isAutoexecEnabledForRelativePath:(NSString *)relativePath {
    NSString *clean = [self sanitizeRelative:relativePath];
    return ![self.disabledAutoexecSet containsObject:clean];
}

- (void)setAutoexecEnabled:(BOOL)enabled forRelativePath:(NSString *)relativePath {
    NSString *clean = [self sanitizeRelative:relativePath];
    if (enabled) {
        [self.disabledAutoexecSet removeObject:clean];
    } else {
        [self.disabledAutoexecSet addObject:clean];
    }
    [self persistDisabledAutoexec];
}

- (NSArray<NSString *> *)enabledAutoexecScriptPaths {
    [self ensureDefaultFolders];
    NSString *autoDir = self.autoexecDirectory;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:autoDir];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *rel = nil;
    while ((rel = [enumerator nextObject])) {
        NSString *full = [autoDir stringByAppendingPathComponent:rel];
        BOOL isDir = NO;
        [fm fileExistsAtPath:full isDirectory:&isDir];
        if (isDir) {
            continue;
        }
        NSString *ext = rel.pathExtension.lowercaseString;
        if (![ext isEqualToString:@"lua"] && ![ext isEqualToString:@"luau"] && ![ext isEqualToString:@"txt"]) {
            continue;
        }
        NSString *vfsRel = [@"autoexec" stringByAppendingPathComponent:rel];
        if ([self isAutoexecEnabledForRelativePath:vfsRel]) {
            [paths addObject:vfsRel];
        }
    }
    [paths sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return paths;
}

- (nullable NSString *)customAssetURLStringForWorkspacePath:(NSString *)relativePath {
    NSString *full = [self resolveWorkspacePath:relativePath];
    if (!full || ![self isFileAtWorkspacePath:relativePath]) {
        return nil;
    }
    return [NSURL fileURLWithPath:full].absoluteString;
}

@end
