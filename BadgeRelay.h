#pragma once
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <string.h>

#define CP26_BADGE_STATE "com.tillman109.carplay26.messages.badge.v1"
#define CP26_BADGE_REQUEST CP26_BADGE_STATE ".request"

// Only call zero/one-argument object getters whose runtime ABI matches.
static inline id CP26BadgeObject(id target, NSString *name, id argument) {
    if (!target) return nil;
    SEL sel = NSSelectorFromString(name);
    @try {
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != (argument ? 3 : 2) || sig.methodReturnType[0] != '@') return nil;
        if (argument && [sig getArgumentTypeAtIndex:2][0] != '@') return nil;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = target; inv.selector = sel;
        if (argument) { __unsafe_unretained id arg = argument; [inv setArgument:&arg atIndex:2]; }
        [inv invoke];
        __unsafe_unretained id result = nil;
        [inv getReturnValue:&result];
        return result;
    } @catch (__unused NSException *e) { return nil; }
}

static inline NSInteger CP26NumericBadge(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return -1;
        double n = [value doubleValue];
        return isfinite(n) && n >= 0 && n <= INT32_MAX && floor(n) == n ? (NSInteger)n : -1;
    }
    if ([value isKindOfClass:NSString.class]) {
        NSString *s = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!s.length || [s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return -1;
        NSScanner *scanner = [NSScanner scannerWithString:s];
        NSInteger n = -1;
        if ([scanner scanInteger:&n] && scanner.isAtEnd && n >= 0 && n <= INT32_MAX) return n;
    }
    return -1;
}

// KVC boxes integer getters. Reject boolean, float, structure and unknown ABIs.
static inline NSInteger CP26BadgeCountFrom(id target) {
    for (NSString *key in @[@"badgeValue", @"badgeCount", @"badgeNumber", @"badgeText", @"badgeString", @"badge"]) {
        @try {
            NSMethodSignature *sig = [target methodSignatureForSelector:NSSelectorFromString(key)];
            if (!sig || sig.numberOfArguments != 2) continue;
            const char *type = sig.methodReturnType;
            if (!type || !type[0] || !strchr("@sSiIlLqQ", type[0])) continue;
            NSInteger count = CP26NumericBadge([target valueForKey:key]);
            if (count >= 0) return count;
        } @catch (__unused NSException *e) {}
    }
    return -1;
}
