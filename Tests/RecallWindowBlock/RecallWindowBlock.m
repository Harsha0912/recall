#import "RecallWindowBlock.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>

extern void recallWindowWasBlocked(const char *what);

static BOOL pretendsReal = NO;
static BOOL isComplete = NO;
static BOOL isMissingSomething = NO;

static BOOL isVirtualMac(void) {
  int value = 0;
  size_t size = sizeof(value);
  return sysctlbyname("kern.hv_vmm_present", &value, &size, NULL, 0) == 0 && value == 1;
}

BOOL RecallMayShowWindows(void) {
  if (!isVirtualMac()) return NO;
  const char *choice = getenv("RECALL_WINDOW_TESTS");
  return choice == NULL || strcmp(choice, "0") != 0;
}

BOOL RecallWindowBlockIsComplete(void) { return isComplete; }

void RecallPretendRealMac(BOOL pretend) { pretendsReal = pretend; }

static BOOL blocked(const char *what) {
  if (!pretendsReal && RecallMayShowWindows()) return NO;
  recallWindowWasBlocked(what);
  return YES;
}

static void replace(Class owner, const char *name, id (^make)(IMP original)) {
  Method method = class_getInstanceMethod(owner, sel_registerName(name));
  if (!method) {
    isMissingSomething = YES;
    fprintf(stderr, "RecallWindowBlock: %s has no %s\n", class_getName(owner), name);
    return;
  }
  IMP original = method_getImplementation(method);
  const char *types = method_getTypeEncoding(method);
  IMP block = imp_implementationWithBlock(make(original));
  if (!class_addMethod(owner, method_getName(method), block, types)) {
    method_setImplementation(method, block);
  }
}

static void blockSender(Class owner, const char *name) {
  SEL selector = sel_registerName(name);
  replace(owner, name, ^id(IMP original) {
    return ^(id me, id sender) {
      if (!blocked(name)) ((void (*)(id, SEL, id))original)(me, selector, sender);
    };
  });
}

static void blockPlain(Class owner, const char *name) {
  SEL selector = sel_registerName(name);
  replace(owner, name, ^id(IMP original) {
    return ^(id me) {
      if (!blocked(name)) ((void (*)(id, SEL))original)(me, selector);
    };
  });
}

static void blockModal(Class owner, const char *name) {
  SEL selector = sel_registerName(name);
  replace(owner, name, ^id(IMP original) {
    return ^NSInteger(id me) {
      if (blocked(name)) return NSModalResponseAbort;
      return ((NSInteger (*)(id, SEL))original)(me, selector);
    };
  });
}

typedef void (^Answer)(NSModalResponse);

static void blockSheet(Class owner, const char *name) {
  SEL selector = sel_registerName(name);
  replace(owner, name, ^id(IMP original) {
    return ^(id me, id window, Answer answer) {
      if (blocked(name)) {
        if (answer) answer(NSModalResponseAbort);
        return;
      }
      ((void (*)(id, SEL, id, Answer))original)(me, selector, window, answer);
    };
  });
}

static void blockWindows(void) {
  Class owner = NSWindow.class;
  blockSender(owner, "makeKeyAndOrderFront:");
  blockSender(owner, "orderFront:");
  blockSender(owner, "orderBack:");
  blockPlain(owner, "orderFrontRegardless");
  blockSheet(owner, "beginSheet:completionHandler:");
  blockSheet(owner, "beginCriticalSheet:completionHandler:");
  SEL order = sel_registerName("orderWindow:relativeTo:");
  replace(owner, "orderWindow:relativeTo:", ^id(IMP original) {
    return ^(id me, NSInteger place, NSInteger other) {
      if (place != NSWindowOut && blocked("orderWindow:relativeTo:")) return;
      ((void (*)(id, SEL, NSInteger, NSInteger))original)(me, order, place, other);
    };
  });
  SEL visible = sel_registerName("setIsVisible:");
  replace(owner, "setIsVisible:", ^id(IMP original) {
    return ^(id me, BOOL shows) {
      if (shows && blocked("setIsVisible:")) return;
      ((void (*)(id, SEL, BOOL))original)(me, visible, shows);
    };
  });
  SEL child = sel_registerName("addChildWindow:ordered:");
  replace(owner, "addChildWindow:ordered:", ^id(IMP original) {
    return ^(id me, id window, NSInteger place) {
      if (blocked("addChildWindow:ordered:")) return;
      ((void (*)(id, SEL, id, NSInteger))original)(me, child, window, place);
    };
  });
}

static void blockQuestions(void) {
  blockModal(NSAlert.class, "runModal");
  blockSheet(NSAlert.class, "beginSheetModalForWindow:completionHandler:");
  for (Class owner in @[ NSSavePanel.class, NSOpenPanel.class ]) {
    blockModal(owner, "runModal");
    blockSheet(owner, "beginSheetModalForWindow:completionHandler:");
    SEL begin = sel_registerName("beginWithCompletionHandler:");
    replace(owner, "beginWithCompletionHandler:", ^id(IMP original) {
      return ^(id me, Answer answer) {
        if (blocked("beginWithCompletionHandler:")) {
          if (answer) answer(NSModalResponseAbort);
          return;
        }
        ((void (*)(id, SEL, Answer))original)(me, begin, answer);
      };
    });
  }
  SEL modal = sel_registerName("runModalForWindow:");
  replace(NSApplication.class, "runModalForWindow:", ^id(IMP original) {
    return ^NSInteger(id me, id window) {
      if (blocked("runModalForWindow:")) return NSModalResponseAbort;
      return ((NSInteger (*)(id, SEL, id))original)(me, modal, window);
    };
  });
  SEL session = sel_registerName("beginModalSessionForWindow:");
  replace(NSApplication.class, "beginModalSessionForWindow:", ^id(IMP original) {
    return ^NSModalSession(id me, id window) {
      if (blocked("beginModalSessionForWindow:")) return NULL;
      return ((NSModalSession (*)(id, SEL, id))original)(me, session, window);
    };
  });
}

static void blockMenusAndPopovers(void) {
  SEL popover = sel_registerName("showRelativeToRect:ofView:preferredEdge:");
  replace(NSPopover.class, "showRelativeToRect:ofView:preferredEdge:", ^id(IMP original) {
    return ^(id me, NSRect rect, id view, NSRectEdge edge) {
      if (blocked("showRelativeToRect:ofView:preferredEdge:")) return;
      ((void (*)(id, SEL, NSRect, id, NSRectEdge))original)(me, popover, rect, view, edge);
    };
  });
  blockSender(NSPopover.class, "showRelativeToToolbarItem:");
  SEL menu = sel_registerName("popUpMenuPositioningItem:atLocation:inView:");
  replace(NSMenu.class, "popUpMenuPositioningItem:atLocation:inView:", ^id(IMP original) {
    return ^BOOL(id me, id item, NSPoint place, id view) {
      if (blocked("popUpMenuPositioningItem:atLocation:inView:")) return NO;
      return ((BOOL (*)(id, SEL, id, NSPoint, id))original)(me, menu, item, place, view);
    };
  });
  SEL context = sel_registerName("popUpContextMenu:withEvent:forView:");
  replace(object_getClass(NSMenu.class), "popUpContextMenu:withEvent:forView:", ^id(IMP original) {
    return ^(id me, id shown, id event, id view) {
      if (blocked("popUpContextMenu:withEvent:forView:")) return;
      ((void (*)(id, SEL, id, id, id))original)(me, context, shown, event, view);
    };
  });
}

static void blockActivation(void) {
  blockPlain(NSApplication.class, "activate");
  SEL force = sel_registerName("activateIgnoringOtherApps:");
  replace(NSApplication.class, "activateIgnoringOtherApps:", ^id(IMP original) {
    return ^(id me, BOOL ignoring) {
      if (blocked("activateIgnoringOtherApps:")) return;
      ((void (*)(id, SEL, BOOL))original)(me, force, ignoring);
    };
  });
  SEL from = sel_registerName("activateFromApplication:options:");
  replace(NSRunningApplication.class, "activateFromApplication:options:", ^id(IMP original) {
    return ^BOOL(id me, id app, NSUInteger options) {
      if (blocked("activateFromApplication:options:")) return NO;
      return ((BOOL (*)(id, SEL, id, NSUInteger))original)(me, from, app, options);
    };
  });
  SEL other = sel_registerName("activateWithOptions:");
  replace(NSRunningApplication.class, "activateWithOptions:", ^id(IMP original) {
    return ^BOOL(id me, NSUInteger options) {
      if (blocked("activateWithOptions:")) return NO;
      return ((BOOL (*)(id, SEL, NSUInteger))original)(me, other, options);
    };
  });
}

typedef void (^Opened)(NSRunningApplication *, NSError *);

static void refuse(Opened answer) {
  if (!answer) return;
  answer(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
}

static void blockOpening(void) {
  Class owner = NSWorkspace.class;
  SEL url = sel_registerName("openURL:");
  replace(owner, "openURL:", ^id(IMP original) {
    return ^BOOL(id me, id target) {
      if (blocked("openURL:")) return NO;
      return ((BOOL (*)(id, SEL, id))original)(me, url, target);
    };
  });
  for (NSString *text in @[
         @"openURL:configuration:completionHandler:",
         @"openApplicationAtURL:configuration:completionHandler:"
       ]) {
    const char *name = sel_getName(NSSelectorFromString(text));
    SEL selector = NSSelectorFromString(text);
    replace(owner, name, ^id(IMP original) {
      return ^(id me, id target, id configuration, Opened answer) {
        if (blocked(name)) return refuse(answer);
        ((void (*)(id, SEL, id, id, Opened))original)(me, selector, target, configuration, answer);
      };
    });
  }
  SEL with = sel_registerName("openURLs:withApplicationAtURL:configuration:completionHandler:");
  replace(owner, sel_getName(with), ^id(IMP original) {
    return ^(id me, id urls, id app, id configuration, Opened answer) {
      if (blocked(sel_getName(with))) return refuse(answer);
      ((void (*)(id, SEL, id, id, id, Opened))original)(me, with, urls, app, configuration, answer);
    };
  });
  blockSender(owner, "activateFileViewerSelectingURLs:");
  SEL file = sel_registerName("selectFile:inFileViewerRootedAtPath:");
  replace(owner, sel_getName(file), ^id(IMP original) {
    return ^BOOL(id me, id path, id root) {
      if (blocked(sel_getName(file))) return NO;
      return ((BOOL (*)(id, SEL, id, id))original)(me, file, path, root);
    };
  });
}

static void blockMenuBarAndPopUps(void) {
  SEL icon = sel_registerName("statusItemWithLength:");
  replace(NSStatusBar.class, "statusItemWithLength:", ^id(IMP original) {
    return ^id(id me, CGFloat length) {
      NSStatusItem *item = ((id (*)(id, SEL, CGFloat))original)(me, icon, length);
      if (blocked("statusItemWithLength:")) item.visible = NO;
      return item;
    };
  });
  for (NSString *text in @[ @"performClickWithFrame:inView:", @"attachPopUpWithFrame:inView:" ]) {
    SEL selector = NSSelectorFromString(text);
    replace(NSPopUpButtonCell.class, sel_getName(selector), ^id(IMP original) {
      return ^(id me, NSRect frame, id view) {
        if (blocked(sel_getName(selector))) return;
        ((void (*)(id, SEL, NSRect, id))original)(me, selector, frame, view);
      };
    });
  }
}

__attribute__((constructor)) static void install(void) {
  @autoreleasepool {
    blockWindows();
    blockQuestions();
    blockMenusAndPopovers();
    blockActivation();
    blockOpening();
    blockMenuBarAndPopUps();
    isComplete = !isMissingSomething;
  }
  if (!isComplete && !RecallMayShowWindows()) {
    fprintf(stderr, "RecallWindowBlock: incomplete, so no test may run on this Mac\n");
    _exit(1);
  }
}
