#import "ModsUI.h"
#import "Mods.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSURL *documents(void) {
    return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

#import "PadMenu.h"
@interface DaisyModList : DaisyPadTable <UIDocumentPickerDelegate>
@property DaisyMods *mods;
@property NSArray *ids;
@property NSArray<NSURL *> *pending;
@property NSString *folderError;
@property BOOL importing;
@property NSDictionary *conflicts;
@end

@implementation DaisyModList
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Mods";
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(scanFolder) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive:)
                                              name:UIApplicationDidBecomeActiveNotification object:nil];
    [self refresh:nil];
}
- (void)becameActive:(NSNotification *)note {
    if (self.view.window && !self.importing) [self scanFolder];
}
- (void)scanFolder {
    NSError *error = nil;
    self.pending = [self.mods pendingArchivesInDocuments:documents() error:&error];
    self.folderError = error.localizedDescription;
    [self.refreshControl endRefreshing];
    [self.tableView reloadData];
}
- (void)refresh:(NSError *)error {
    NSMutableArray *ids = self.mods.order.mutableCopy;
    for (NSString *uid in [self.mods.installed.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (![ids containsObject:uid]) [ids addObject:uid];
    self.ids = ids;
    self.conflicts = self.mods.conflicts;
    [self scanFolder];
    if (error) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Mod change failed" message:error.localizedDescription
                                                           preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    }
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return 3; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 2 : section == 1 ? self.pending.count : self.ids.count;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"Documents/Mods";
    return section ? [NSString stringWithFormat:@"Installed · %lu enabled",(unsigned long)self.mods.order.count] : nil;
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
#ifdef DAISY_LIBRARY_HOST       // open only while its game does not run
    if (!section) return @"Changes apply the next time you play.";
#endif
    if (!section) return !daisy_mod_root() ? @"Changes apply when you play." :
        @"Save your game, close the app from the app switcher and reopen it to apply changes.";
    if (section == 1) return self.folderError ?: (self.pending.count ?
        @"Tap an archive to import it. The original stays in this folder." :
        @"Copy a ZIP or .daisymod here and pull down to refresh. No file picker needed.");
    return self.ids.count ? @"The first enabled mod wins conflicts. Tap a name to reorder or remove it." :
        @"New mods start disabled.";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    UIListContentConfiguration *item = c.defaultContentConfiguration;
    if (!path.section) {
        item.text = path.row ? @"Import Mod" : @"Profile";
        item.secondaryText = path.row ? @"ZIP or .daisymod" : self.mods.profile;
        item.image = [UIImage systemImageNamed:path.row ? @"square.and.arrow.down" : @"person.crop.circle"];
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (path.section == 1) {
        item.text = self.pending[path.row].lastPathComponent;
        item.secondaryText = @"Tap to import";
        item.image = [UIImage systemImageNamed:@"doc.zipper"];
        c.accessibilityTraits |= UIAccessibilityTraitButton;
    } else {
        NSString *uid = self.ids[path.row];
        NSDictionary *m = self.mods.installed[uid];
        UISwitch *toggle = [UISwitch new];
        toggle.on = path.row < self.mods.order.count;
        toggle.enabled = !m[@"blocked"];
        toggle.accessibilityLabel = m[@"name"];
        toggle.accessibilityIdentifier = uid;
        [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
        c.accessoryView = toggle;
        item.text = toggle.on ? [NSString stringWithFormat:@"%ld. %@",(long)path.row+1,m[@"name"]] : m[@"name"];
        NSMutableArray *lines = [NSMutableArray array];
        if ([m[@"version"] length]) [lines addObject:[@"v" stringByAppendingString:m[@"version"]]];
        if (m[@"blocked"]) [lines addObject:m[@"blocked"]];
        NSArray *hits = self.conflicts[uid];
        if (hits.count) [lines addObject:[NSString stringWithFormat:@"%lu conflicts · %@",(unsigned long)hits.count,hits.firstObject]];
        if (m[@"blocked"] || hits.count) item.secondaryTextProperties.color = UIColor.systemOrangeColor;
        if ([m[@"description"] length]) [lines addObject:m[@"description"]];
        item.secondaryTextProperties.numberOfLines = 0;
        item.secondaryText = [lines componentsJoinedByString:@"\n"];
    }
    c.contentConfiguration = item;
    return c;
}
- (void)toggle:(UISwitch *)toggle {
    NSMutableArray *order = self.mods.order.mutableCopy;
    if (toggle.on) [order addObject:toggle.accessibilityIdentifier];
    else [order removeObject:toggle.accessibilityIdentifier];
    NSError *e = nil;
    [self.mods setOrder:order error:&e];
    [self refresh:e];
}
- (void)createProfile {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"New profile" message:@"Copy the current load order."
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f){ f.placeholder = @"Name"; }];
    __weak UIAlertController *weak = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        NSError *e = nil;
        [self.mods selectProfile:weak.textFields.firstObject.text create:YES error:&e];
        [self refresh:e];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section == 1) {
        [self importArchive:self.pending[path.row] local:YES];
        return;
    }
    if (!path.section && path.row) {
        UTType *custom = [UTType typeWithFilenameExtension:@"daisymod"] ?: UTTypeData;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeZIP,custom] asCopy:NO];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }
    NSString *uid = path.section ? self.ids[path.row] : nil;
    NSDictionary *m = uid ? self.mods.installed[uid] : nil;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:m[@"name"] ?: @"Profiles"
        message:uid ? m[@"blocked"] ?: [NSString stringWithFormat:@"%lu files · Removal affects all profiles.",(unsigned long)[m[@"files"] count]] : nil
        preferredStyle:UIAlertControllerStyleAlert];
    if (uid) {
        for (NSInteger delta=-1; delta<=1; delta+=2) {
            NSInteger to = path.row + delta;
            if (path.row >= self.mods.order.count || to < 0 || to >= (NSInteger)self.mods.order.count) continue;
            [a addAction:[UIAlertAction actionWithTitle:delta<0 ? @"Move Up" : @"Move Down" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
                NSMutableArray *order = self.mods.order.mutableCopy;
                [order exchangeObjectAtIndex:path.row withObjectAtIndex:to];
                NSError *e = nil; [self.mods setOrder:order error:&e]; [self refresh:e];
            }]];
        }
        [a addAction:[UIAlertAction actionWithTitle:@"Remove Mod" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
            NSError *e = nil; [self.mods remove:uid error:&e]; [self refresh:e];
        }]];
    } else {
        for (NSString *name in self.mods.profiles)
            [a addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
                NSError *e = nil; [self.mods selectProfile:name create:NO error:&e]; [self refresh:e];
            }]];
        [a addAction:[UIAlertAction actionWithTitle:@"New Profile" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){ [self createProfile]; }]];
        if (self.mods.profiles.count > 1)
            [a addAction:[UIAlertAction actionWithTitle:@"Delete Current Profile" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
                NSError *e = nil; [self.mods deleteProfile:self.mods.profile error:&e]; [self refresh:e];
            }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [self importArchive:urls.firstObject local:NO];
}
- (void)importArchive:(NSURL *)url local:(BOOL)local {
    if (!url || self.importing) return;
    self.importing = YES;
    NSURL *root = self.mods.root;
    UINavigationController *nav = self.navigationController;
    nav.view.userInteractionEnabled = NO;
    BOOL modal = nav.modalInPresentation;
    nav.modalInPresentation = YES;
    self.title = @"Importing…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSError *coordError = nil;
        __block NSError *error = nil;
        __block NSString *uid = nil;
        DaisyMods *next = [[DaisyMods alloc] initWithRoot:root];
        if (local) {
            uid = [next installLocal:url error:&error];
            fprintf(stderr, "DAISY Mods: Documents/Mods/%s %s\n", url.lastPathComponent.UTF8String,
                    uid ? "imported" : error.localizedDescription.UTF8String);
        } else {
            BOOL access = [url startAccessingSecurityScopedResource];
            [[NSFileCoordinator new] coordinateReadingItemAtURL:url options:0 error:&coordError byAccessor:^(NSURL *file) {
                uid = [next install:file error:&error];
            }];
            if (access) [url stopAccessingSecurityScopedResource];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            nav.view.userInteractionEnabled = YES;
            nav.modalInPresentation = modal;
            self.importing = NO;
            self.title = @"Mods";
            self.mods = next;
            [self refresh:error ?: coordError];
            NSUInteger row = uid ? [self.ids indexOfObject:uid] : NSNotFound;
            if (row != NSNotFound)
                [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:2]
                                      atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
        });
    });
}
@end

UIViewController *daisy_mod_controller(NSURL *root) {
    DaisyModList *list = [[DaisyModList alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.mods = [[DaisyMods alloc] initWithRoot:root];
    return list;
}
