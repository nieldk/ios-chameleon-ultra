#import <Foundation/Foundation.h>

#if __has_attribute(swift_private)
#define AC_SWIFT_PRIVATE __attribute__((swift_private))
#else
#define AC_SWIFT_PRIVATE
#endif

/// The resource bundle ID.
static NSString * const ACBundleID AC_SWIFT_PRIVATE = @"dk.sec1.chameleonultra";

/// The "AccentColor" asset catalog color resource.
static NSString * const ACColorNameAccentColor AC_SWIFT_PRIVATE = @"AccentColor";

/// The "PhreakBg" asset catalog color resource.
static NSString * const ACColorNamePhreakBg AC_SWIFT_PRIVATE = @"PhreakBg";

/// The "LaunchIcon" asset catalog image resource.
static NSString * const ACImageNameLaunchIcon AC_SWIFT_PRIVATE = @"LaunchIcon";

/// The "Mark" asset catalog image resource.
static NSString * const ACImageNameMark AC_SWIFT_PRIVATE = @"Mark";

#undef AC_SWIFT_PRIVATE
