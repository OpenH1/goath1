/*
VISUAL_SETUP.H

First-run "Choose Your Graphics" modal screen
(port/assets/menus/screens/visual_setup.xml), opened once over the main menu
when display.setup_completed is false.
*/

#ifndef __VISUAL_SETUP_H
#define __VISUAL_SETUP_H

struct widget_instance;
struct event_record;
struct menu_table_source;

/* each frame (main.c): opens the first-run modal once over the main menu
when appropriate, or opens screens/dlss_addon right after Path Tracing is
picked on an NVIDIA RTX GPU without DLSS installed */
void visual_setup_frame(int main_menu_loaded);

/* the screen's table source ("visual_setup.choices"), bindings
("visual_setup.*") and actions ("visual_setup select", "visual_setup skip") */
extern struct menu_table_source const visual_setup_choices_source;
int visual_setup_value(char const *name, char *value, unsigned long size);
int visual_setup_action(struct widget_instance *widget, struct event_record *event, char const *name, short row,
	int *deleted);

#endif
