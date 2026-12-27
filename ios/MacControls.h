/* The touch controls of a running Mac game: ios/TouchController.m, ios/TouchDeck.m and ios/AppHost.m ask daisy_mac first and
 * the runtimes of Windows games after it. NULL while no Mac game was loaded. ios/Library.m fills it in. */
#pragma once
#import "../macios/kit/Controls.h"
extern const TransplantControls *daisy_mac;
