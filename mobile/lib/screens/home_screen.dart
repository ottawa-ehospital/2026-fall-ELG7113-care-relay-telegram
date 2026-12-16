import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../theme.dart';
import 'chats_tab.dart';
import 'conversation_screen.dart';
import 'calendar_tab.dart';
import 'insights_tab.dart';
import 'settings_tab.dart';

/// The app's five tabs. Each keeps its place (scroll, typed text) while you switch.
///   Assistant  talk to the assistant (voice or text); what people write to you shows up and is read aloud
///   Chats      your Telegram chats and contacts: read, reply yourself, or ask the assistant about one
///   Calendar   what is scheduled, by the hour (Day / Week / Month): tap an hour to schedule a message there
///   Insights   charts of your activity
///   Settings   Telegram account, voice, appearance, help
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  static const destinations = [
    (Icons.auto_awesome_outlined, Icons.auto_awesome, 'Assistant'),
    (Icons.forum_outlined, Icons.forum, 'Chats'),
    (Icons.calendar_month_outlined, Icons.calendar_month, 'Calendar'),
    (Icons.insights_outlined, Icons.insights, 'Insights'),
    (Icons.tune_outlined, Icons.tune, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final unread = s.unreadChats;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        // Hidden tabs keep their state but run no animations (a spinner in a tab you cannot see would keep the
        // phone drawing frames).
        child: IndexedStack(index: s.tab, children: [
          for (final (i, tab) in const [ConversationScreen(), ChatsTab(), CalendarTab(), InsightsTab(), SettingsTab()].indexed)
            TickerMode(enabled: i == s.tab, child: tab),
        ]),
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
        child: NavigationBar(
          selectedIndex: s.tab,
          onDestinationSelected: s.goTo,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          destinations: [
            for (var i = 0; i < destinations.length; i++)
              NavigationDestination(
                icon: _withBadge(Icon(destinations[i].$1), i == 1 ? unread : 0),
                selectedIcon: _withBadge(Icon(destinations[i].$2), i == 1 ? unread : 0),
                label: destinations[i].$3,
              ),
          ],
        ),
      ),
    );
  }

  static Widget _withBadge(Widget icon, int count) =>
      count > 0 ? Badge(label: Text(count > 99 ? '99+' : '$count'), backgroundColor: AppColors.alarm, child: icon) : icon;
}
