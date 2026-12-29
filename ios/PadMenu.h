/* Menus that a game controller or a hardware keyboard can use, in every app: the library, the launcher and the settings.
 *
 * iOS moves its own focus with a keyboard only, so the controller is read here and its buttons go to the view controller
 * that is in front. While one of these is in front the game reads no buttons (daisy_pad_menu, ios/TouchController.m). In a
 * game, View and Menu held together open the settings: one button alone always belongs to the game. */
#pragma once
#import <UIKit/UIKit.h>

typedef NS_ENUM(int, DaisyPress) { PressUp, PressDown, PressLeft, PressRight, PressA, PressB, PressX, PressY, PressLB, PressRB, PressMenu, PressView, PressCount };
@protocol DaisyPadMenu <NSObject>
- (void)padPress:(DaisyPress)press;
@end

void daisy_pad_start(void);                 /* once, at launch */
int daisy_pad_menu(void);                   /* a menu has the controller now; any thread */
BOOL daisy_pad_here(void);                  /* a controller is connected; DaisyPadsChanged is posted when that changes */
NSString *daisy_pad_name(void);
UIImage *daisy_pad_glyph(DaisyPress press); /* the button as this controller has it */
NSArray<UIKeyCommand *> *daisy_pad_keys(void);      /* arrows, Return and Escape as the same presses, for keyCommands */

/* What the buttons do here, as a line of glyphs and words: @[@[@(PressA), @"Play"], …]. Gone while no controller is connected. */
@interface DaisyPadHints : UIStackView
@property(nonatomic) NSArray<NSArray *> *hints;
@property(nonatomic) UIColor *ink;
@end

/* A question in the system's own alert. The first answer that takes nothing away is chosen to begin with. A controller moves
 * the choice, which the alert shows as its preferred answer. A title without a letter is a number to compare, and gets a sheet. */
typedef NS_ENUM(int, DaisyAnswerKind) { AnswerPlain, AnswerCancel, AnswerRemoves };
@interface DaisyAnswer : NSObject
+ (instancetype)named:(NSString *)title kind:(DaisyAnswerKind)kind does:(dispatch_block_t)does;
@end
void daisy_ask(UIViewController *over, NSString *title, NSString *message, NSArray<DaisyAnswer *> *answers);
/* Several things to do with what was chosen: a menu that opens from that row or button. Without one, and for a controller, it is an alert. */
void daisy_choose(UIViewController *over, UIView *from, NSString *title, NSString *message, NSArray<DaisyAnswer *> *answers);
void daisy_tell(UIViewController *over, NSString *title, NSString *message);

/* One line for a game's launch options: nothing the keyboard would change by itself. */
UITextField *daisy_options_field(void);

/* A Mac app's rows are only as high as their words, and its controls sit against the lines between them. These give a row air. */
BOOL daisy_mac_look(void);
void daisy_roomy(UITableViewCell *cell);                    /* after its content configuration is set */
/* One of several, as a menu that shows the one chosen. A controller changes it without opening it. */
UIButton *daisy_menu_of(UISegmentedControl *choices);       /* chooses in `choices`, which stays the one that holds the answer */

/* A table whose rows can be reached without touch: up and down choose, A does what a tap does or turns a switch, left and
 * right change a choice or a slider, B goes back. */
@interface DaisyPadTable : UITableViewController <DaisyPadMenu>
@property(nonatomic) NSIndexPath *at;                       /* the chosen row; nil until a controller or keyboard is used */
@property(nonatomic, copy) BOOL (^above)(DaisyPress press); /* gets the presses while nothing is chosen; NO: the first row is, now */
- (void)goBack;
@end
