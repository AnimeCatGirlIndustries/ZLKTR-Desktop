// The macOS shell's window, menus and loop (docs/spec/shell.md, The macOS shell). It draws
// what the application publishes and says, and posts what the person did as the
// application's own command lines. It decides nothing: no rule of the application is here.
#import <AppKit/AppKit.h>
#import <stdatomic.h>
#import "zlktr.h"

static NSString *text(const char *bytes, size_t len) {
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
}

@interface Controller : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate>
- (void)build;
- (void)refresh;
- (void)show;
- (BOOL)filled;
- (BOOL)snapshotTo:(NSString *)path;
@end

@implementation Controller {
    NSWindow *_window;
    NSTextField *_name;
    NSTextField *_folder;
    NSPopUpButton *_network;
    NSTextField *_status;
    NSTextField *_code;
    NSButton *_pair;
    NSTableView *_deviceTable;
    NSTableView *_activityTable;

    // What was last read: a section that met a write keeps what is here.
    ZlThis _this;
    ZlShare _share;
    ZlPairing _pairing;
    ZlDevice _devices[ZL_DEVICES_MOST];
    NSInteger _deviceCount;
    ZlNetwork _networks[ZL_NETWORKS_MOST];
    NSInteger _networkCount;
    // What the menu of networks was last built from: it is built again only when they or
    // the choice differ, so a menu the person has open is not replaced under them.
    NSString *_menuBuiltFrom;
    BOOL _read;
    NSMutableArray<NSString *> *_events;
}

// ---- the window

- (NSTextField *)label:(NSString *)string {
    NSTextField *label = [NSTextField labelWithString:string];
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return label;
}

- (NSTextField *)caption:(NSString *)string {
    NSTextField *label = [self label:string];
    label.textColor = NSColor.secondaryLabelColor;
    [label.widthAnchor constraintEqualToConstant:96].active = YES;
    label.alignment = NSTextAlignmentRight;
    return label;
}

- (NSTextField *)field:(SEL)action width:(CGFloat)width {
    NSTextField *field = [NSTextField textFieldWithString:@""];
    field.target = self;
    field.action = action;
    [field.widthAnchor constraintEqualToConstant:width].active = YES;
    return field;
}

- (NSStackView *)row:(NSArray<NSView *> *)views {
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeFirstBaseline;
    row.spacing = 8;
    return row;
}

- (NSScrollView *)table:(NSTableView *__strong *)table columns:(NSArray<NSArray *> *)columns {
    NSTableView *view = [[NSTableView alloc] initWithFrame:NSZeroRect];
    for (NSArray *spec in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:spec[0]];
        column.title = spec[0];
        column.width = [spec[1] doubleValue];
        column.editable = NO;
        [view addTableColumn:column];
    }
    view.dataSource = self;
    view.delegate = self;
    view.usesAlternatingRowBackgroundColors = YES;
    view.allowsMultipleSelection = NO;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.documentView = view;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    *table = view;
    return scroll;
}

- (void)build {
    _events = [NSMutableArray array];
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 780, 640)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                    NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                            backing:NSBackingStoreBuffered
                                              defer:YES];
    _window.title = @"ZLKTR";
    _window.releasedWhenClosed = NO;
    _window.contentMinSize = NSMakeSize(640, 480);

    _name = [self field:@selector(nameChanged:) width:260];
    _folder = [self label:@""];
    [_folder setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    _network = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _network.target = self;
    _network.action = @selector(networkChosen:);
    [_network.widthAnchor constraintGreaterThanOrEqualToConstant:200].active = YES;
    _status = [self label:@""];
    _status.textColor = NSColor.secondaryLabelColor;
    _code = [self label:@""];
    _code.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _pair = [NSButton buttonWithTitle:@"Pair…" target:self action:@selector(pair:)];

    NSScrollView *devices = [self table:&_deviceTable columns:@[ @[ @"Device", @220 ], @[ @"Kind", @80 ], @[ @"Address", @170 ], @[ @"Heard", @60 ], @[ @"Paired", @60 ] ]];
    NSScrollView *activity = [self table:&_activityTable columns:@[ @[ @"#", @44 ], @[ @"Activity", @660 ] ]];
    _activityTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;

    NSTextField *devicesTitle = [self label:@"Devices"];
    devicesTitle.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    NSTextField *activityTitle = [self label:@"Activity"];
    activityTitle.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];

    NSStackView *column = [NSStackView stackViewWithViews:@[
        [self row:@[ [self caption:@"Name"], _name ]],
        [self row:@[
            [self caption:@"Sharing"], _folder,
            [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseFolder:)],
            [NSButton buttonWithTitle:@"Stop Sharing" target:self action:@selector(stopSharing:)]
        ]],
        [self row:@[ [self caption:@"Announce on"], _network ]],
        [self row:@[ [self caption:@""], _status ]],
        [self row:@[
            [self caption:@"Pairing code"], _code,
            [NSButton buttonWithTitle:@"Show Code" target:self action:@selector(showCode:)],
            [NSButton buttonWithTitle:@"Hide" target:self action:@selector(hideCode:)]
        ]],
        [self row:@[ devicesTitle, _pair ]],
        devices,
        activityTitle,
        activity,
    ]];
    column.orientation = NSUserInterfaceLayoutOrientationVertical;
    column.alignment = NSLayoutAttributeLeading;
    column.spacing = 10;
    column.edgeInsets = NSEdgeInsetsMake(16, 16, 16, 16);
    column.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *content = _window.contentView;
    [content addSubview:column];
    [NSLayoutConstraint activateConstraints:@[
        [column.topAnchor constraintEqualToAnchor:content.topAnchor],
        [column.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [column.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [column.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [devices.widthAnchor constraintEqualToAnchor:column.widthAnchor constant:-32],
        [activity.widthAnchor constraintEqualToAnchor:column.widthAnchor constant:-32],
        [devices.heightAnchor constraintEqualToConstant:140],
        [activity.heightAnchor constraintGreaterThanOrEqualToConstant:140],
    ]];
    [activity setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
}

- (void)show {
    [_window center];
    [_window makeKeyAndOrderFront:nil];
}

// ---- what the application publishes and says, drawn

- (void)refresh {
    BOOL again = NO;
    ZlThis this;
    if (zl_read_this(&this)) _this = this; else again = YES;
    ZlShare share;
    if (zl_read_share(&share)) _share = share; else again = YES;
    ZlPairing pairing;
    if (zl_read_pairing(&pairing)) _pairing = pairing; else again = YES;
    ZlDevice devices[ZL_DEVICES_MOST];
    int count = zl_read_devices(devices);
    if (count >= 0) {
        memcpy(_devices, devices, sizeof devices);
        _deviceCount = count;
    } else again = YES;
    ZlNetwork networks[ZL_NETWORKS_MOST];
    count = zl_read_networks(networks);
    if (count >= 0) {
        memcpy(_networks, networks, sizeof networks);
        _networkCount = count;
    } else again = YES;
    if (!again) _read = YES;

    ZlEvent event;
    BOOL said = NO;
    while (zl_take_event(&event)) {
        [_events addObject:[NSString stringWithFormat:@"%u\t%@", event.number, text(event.text, event.len)]];
        said = YES;
    }

    // A field being typed in is the person's until they are done with it.
    if (_name.currentEditor == nil) _name.stringValue = text(_this.name, _this.name_len);
    [self buildNetworkMenu];
    _folder.stringValue = _share.folder_len != 0 ? text(_share.folder, _share.folder_len) : @"Nothing";

    NSMutableString *status = [NSMutableString string];
    if (_this.port == 0) {
        [status appendString:@"Not listening"];
    } else if (_this.discovery == 1) {
        [status appendFormat:@"Serving at %u.%u.%u.%u:%u, and announced there", _this.address[0], _this.address[1], _this.address[2], _this.address[3], _this.port];
    } else if (_this.discovery == 2) {
        [status appendFormat:@"Serving on port %u; the announcement is failing and is tried again (see Activity)", _this.port];
    } else {
        [status appendFormat:@"Serving on port %u, not announced: controllers will not find this computer", _this.port];
    }
    [status appendFormat:@" · %u connected", _share.connections];
    _status.stringValue = status;

    if (_pairing.showing) {
        _code.stringValue = [NSString stringWithFormat:@"%@   %u s, %u tries left", text(_pairing.code, ZL_CODE_DIGITS), _pairing.seconds_left, _pairing.tries_left];
    } else {
        _code.stringValue = @"None shown";
    }

    NSInteger selected = _deviceTable.selectedRow;
    [_deviceTable reloadData];
    if (selected >= 0 && selected < _deviceCount) {
        [_deviceTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selected] byExtendingSelection:NO];
    }
    [self enablePair];
    if (said) {
        [_activityTable reloadData];
        [_activityTable scrollRowToVisible:(NSInteger)_events.count - 1];
    }
    // A section that met a write is read again at once.
    if (again) zl_shell_wake();
}

// The menu of networks: none, each network found, and the one asked for when it is not
// among them. Each item holds the interface's name; the first holds none.
- (void)buildNetworkMenu {
    NSString *chosen = text(_this.ifname, _this.ifname_len);
    NSMutableString *from = [NSMutableString stringWithFormat:@"%@|", chosen];
    for (NSInteger i = 0; i < _networkCount; i++) {
        const ZlNetwork *n = &_networks[i];
        [from appendFormat:@"%@=%u.%u.%u.%u|", text(n->name, n->name_len), n->address[0], n->address[1], n->address[2], n->address[3]];
    }
    if ([from isEqualToString:_menuBuiltFrom]) return;
    _menuBuiltFrom = from;

    [_network removeAllItems];
    [_network addItemWithTitle:@"Not announced"];
    NSInteger selected = 0;
    for (NSInteger i = 0; i < _networkCount; i++) {
        const ZlNetwork *n = &_networks[i];
        NSString *name = text(n->name, n->name_len);
        [_network addItemWithTitle:[NSString stringWithFormat:@"%@ — %u.%u.%u.%u", name, n->address[0], n->address[1], n->address[2], n->address[3]]];
        _network.lastItem.representedObject = name;
        if ([name isEqualToString:chosen]) selected = i + 1;
    }
    if (chosen.length != 0 && selected == 0) {
        [_network addItemWithTitle:[NSString stringWithFormat:@"%@ — not connected", chosen]];
        _network.lastItem.representedObject = chosen;
        selected = _network.numberOfItems - 1;
    }
    [_network selectItemAtIndex:selected];
}

- (BOOL)filled {
    return _read && _this.uid != 0 && _deviceTable.numberOfRows == _deviceCount && _activityTable.numberOfRows == (NSInteger)_events.count;
}

- (void)enablePair {
    NSInteger row = _deviceTable.selectedRow;
    _pair.enabled = row >= 0 && row < _deviceCount && _devices[row].port != 0 && !_pairing.outward;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return table == _deviceTable ? _deviceCount : (NSInteger)_events.count;
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSUInteger at = [table.tableColumns indexOfObject:column];
    if (table == _activityTable) {
        NSArray<NSString *> *parts = [_events[(NSUInteger)row] componentsSeparatedByString:@"\t"];
        if (at == 0) return parts[0];
        return [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)] componentsJoinedByString:@"\t"];
    }
    const ZlDevice *device = &_devices[row];
    switch (at) {
        case 0:
            return device->name_len != 0 ? text(device->name, device->name_len) : [NSString stringWithFormat:@"%016llx", device->uid];
        case 1:
            return text(device->kind, device->kind_len);
        case 2:
            if (device->port == 0) return @"";
            return [NSString stringWithFormat:@"%u.%u.%u.%u:%u", device->address[0], device->address[1], device->address[2], device->address[3], device->port];
        case 3:
            return device->heard ? @"yes" : @"no";
        default:
            return device->paired ? @"yes" : @"no";
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (notification.object == _deviceTable) [self enablePair];
}

// ---- what the person did, posted

- (void)post:(NSString *)line {
    const char *bytes = line.UTF8String;
    const char *why = zl_post(bytes, strlen(bytes));
    if (why == NULL) return;
    // What the application could not take is shown where what it says is shown.
    [_events addObject:[NSString stringWithFormat:@"\trefused %@: %s", line, why]];
    [_activityTable reloadData];
    [_activityTable scrollRowToVisible:(NSInteger)_events.count - 1];
}

- (void)nameChanged:(id)sender {
    (void)sender;
    [self post:[@"name " stringByAppendingString:_name.stringValue]];
}

- (void)networkChosen:(id)sender {
    (void)sender;
    NSString *name = _network.selectedItem.representedObject;
    [self post:name != nil ? [@"announce " stringByAppendingString:name] : @"announce"];
}

- (void)chooseFolder:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.prompt = @"Share";
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK && panel.URL.path != nil) [self post:[@"share " stringByAppendingString:panel.URL.path]];
    }];
}

- (void)stopSharing:(id)sender {
    (void)sender;
    [self post:@"share"];
}

- (void)showCode:(id)sender {
    (void)sender;
    [self post:@"show_code"];
}

- (void)hideCode:(id)sender {
    (void)sender;
    [self post:@"hide_code"];
}

- (void)pair:(id)sender {
    (void)sender;
    NSInteger row = _deviceTable.selectedRow;
    if (row < 0 || row >= _deviceCount) return;
    uint64_t uid = _devices[row].uid;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Pair with %@", text(_devices[row].name, _devices[row].name_len)];
    alert.informativeText = @"Ask the device to show its pairing code, then type the six digits here.";
    [alert addButtonWithTitle:@"Pair"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *digits = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 120, 24)];
    digits.placeholderString = @"000000";
    alert.accessoryView = digits;
    alert.window.initialFirstResponder = digits;
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) return;
        [self post:[NSString stringWithFormat:@"pair %016llx %@", uid, digits.stringValue]];
    }];
}

// ---- the application's life

// Quitting leaves the loop, so that the application is stopped in order: its
// announcement withdrawn, its connections closed.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [sender stop:nil];
    // `stop:` takes effect when an event is next handled
    [sender postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                         location:NSZeroPoint
                                    modifierFlags:0
                                        timestamp:0
                                     windowNumber:0
                                          context:nil
                                          subtype:0
                                            data1:0
                                            data2:0]
              atStart:YES];
    return NSTerminateCancel;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)sender {
    (void)sender;
    return YES;
}

// The window's content drawn into a picture, over the window's own background colour: the
// window is never shown, so nothing else would paint behind its views.
- (BOOL)snapshotTo:(NSString *)path {
    NSView *content = _window.contentView;
    [content layoutSubtreeIfNeeded];
    NSBitmapImageRep *picture = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:picture];
    [content.effectiveAppearance performAsCurrentDrawingAppearance:^{
        [NSColor.windowBackgroundColor setFill];
        NSRectFill(content.bounds);
    }];
    [NSGraphicsContext restoreGraphicsState];
    [content cacheDisplayInRect:content.bounds toBitmapImageRep:picture];
    return [[picture representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

@end

static NSMenu *menus(void) {
    NSMenu *bar = [NSMenu new];

    NSMenu *application = [NSMenu new];
    [application addItemWithTitle:@"About ZLKTR" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [application addItem:NSMenuItem.separatorItem];
    [application addItemWithTitle:@"Hide ZLKTR" action:@selector(hide:) keyEquivalent:@"h"];
    [application addItemWithTitle:@"Quit ZLKTR" action:@selector(terminate:) keyEquivalent:@"q"];
    [bar addItemWithTitle:@"" action:NULL keyEquivalent:@""].submenu = application;

    // Without these a text field takes no cut, copy or paste from the keyboard.
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit addItemWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [bar addItemWithTitle:@"" action:NULL keyEquivalent:@""].submenu = edit;

    NSMenu *window = [[NSMenu alloc] initWithTitle:@"Window"];
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    [bar addItemWithTitle:@"" action:NULL keyEquivalent:@""].submenu = window;
    NSApp.windowsMenu = window;
    return bar;
}

// ---- the bridge: what the application calls

static Controller *controller;
static atomic_bool wake_queued;

void zl_shell_wake(void) {
    // One block queued at a time: a wake that finds one waiting adds nothing.
    if (atomic_exchange(&wake_queued, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&wake_queued, false);
        [controller refresh];
    });
}

int zl_shell_run(bool smoke, const char *snapshot) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        controller = [Controller new];
        [controller build];
        [controller refresh];
        if (smoke) {
            if (![controller filled]) return 1;
            if (snapshot != NULL && ![controller snapshotTo:@(snapshot)]) return 1;
            return 0;
        }
        application.delegate = controller;
        application.activationPolicy = NSApplicationActivationPolicyRegular;
        application.mainMenu = menus();
        [controller show];
        if (@available(macOS 14.0, *)) {
            [application activate];
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [application activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
        }
        [application run];
        controller = nil;
        return 0;
    }
}
