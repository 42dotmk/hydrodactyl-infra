// LAN Announcer: Quake/UT-style kill announcements for the 42.mk LAN CS servers.
//
//   first blood, headshot (to killer and victim), knife humiliation, team killer,
//   multi-kills within MULTIKILL_WINDOW seconds (double kill ... holy shit),
//   kill streaks without dying (killing spree ... godlike), "prepare to fight" each round.
//
// One sound and one HUD line per kill, the most notable event wins. cvar lan_announcer 0 turns it off.
// Sounds: sound/quake/<name>.wav, converted by build.sh from the pinned pack (sources.lock src-quakesounds).
#include <amxmodx>

#define MULTIKILL_WINDOW 3.0

// SOUNDS-BEGIN: build.sh converts exactly these names; keep every name used below in this list.
new const SOUNDS[][] = {
    "prepare", "firstblood", "headshot", "humiliation", "teamkiller",
    "doublekill", "triplekill", "multikill", "megakill", "ultrakill", "monsterkill", "ludicrouskill", "holyshit",
    "killingspree", "rampage", "dominating", "unstoppable", "godlike"
};
// SOUNDS-END

new const MULTI_SND[][] = { "doublekill", "triplekill", "multikill", "megakill", "ultrakill", "monsterkill", "ludicrouskill", "holyshit" };
new const MULTI_TXT[][] = { "DOUBLE KILL", "TRIPLE KILL", "MULTI KILL", "MEGA KILL", "ULTRA KILL", "MONSTER KILL", "LUDICROUS KILL", "HOLY SHIT" };

new const STREAK_AT[] = { 3, 5, 7, 9, 12 };
new const STREAK_SND[][] = { "killingspree", "rampage", "dominating", "unstoppable", "godlike" };
new const STREAK_TXT[][] = { "is on a KILLING SPREE", "is on a RAMPAGE", "is DOMINATING", "is UNSTOPPABLE", "is GODLIKE" };

new g_streak[33], g_multi[33], Float:g_lastKill[33];
new bool:g_firstBlood;
new g_enabled;

public plugin_precache()
{
    new path[64];
    for (new i = 0; i < sizeof SOUNDS; i++) {
        formatex(path, charsmax(path), "quake/%s.wav", SOUNDS[i]);
        precache_sound(path);
    }
}

public plugin_init()
{
    register_plugin("LAN Announcer", "1.0", "42.mk");
    g_enabled = register_cvar("lan_announcer", "1");
    register_event("DeathMsg", "OnDeath", "a");
    register_event("HLTV", "OnNewRound", "a", "1=0", "2=0");
}

public client_disconnected(id)
{
    g_streak[id] = 0;
    g_multi[id] = 0;
}

public OnNewRound()
{
    g_firstBlood = false;
    if (get_pcvar_num(g_enabled))
        play(0, "prepare");
}

play(id, const snd[])
{
    client_cmd(id, "spk ^"quake/%s^"", snd);
}

announce(r, g, b, const fmt[], any:...)
{
    new msg[128];
    vformat(msg, charsmax(msg), fmt, 5);
    set_hudmessage(r, g, b, -1.0, 0.22, 0, 0.0, 2.5, 0.1, 0.3, -1);
    show_hudmessage(0, "%s", msg);
}

public OnDeath()
{
    new killer = read_data(1), victim = read_data(2), headshot = read_data(3);
    new weapon[16];
    read_data(4, weapon, charsmax(weapon));

    if (1 <= victim <= 32) {
        g_streak[victim] = 0;
        g_multi[victim] = 0;
    }
    if (!get_pcvar_num(g_enabled) || !(1 <= killer <= 32) || killer == victim || !is_user_connected(killer))
        return;

    new name[32], victimName[32];
    get_user_name(killer, name, charsmax(name));
    get_user_name(victim, victimName, charsmax(victimName));

    if (get_user_team(killer) == get_user_team(victim)) {
        play(0, "teamkiller");
        announce(255, 60, 60, "%s is a TEAMKILLER", name);
        return;
    }

    new Float:now = get_gametime();
    g_multi[killer] = (now - g_lastKill[killer] <= MULTIKILL_WINDOW) ? g_multi[killer] + 1 : 1;
    g_lastKill[killer] = now;
    g_streak[killer]++;
    new bool:first = !g_firstBlood;
    g_firstBlood = true;

    if (g_multi[killer] >= 2) {
        new i = min(g_multi[killer] - 2, sizeof MULTI_SND - 1);
        play(0, MULTI_SND[i]);
        announce(255, 140, 0, "%s: %s!", name, MULTI_TXT[i]);
        return;
    }
    for (new i = sizeof STREAK_AT - 1; i >= 0; i--) {
        if (g_streak[killer] == STREAK_AT[i]) {
            play(0, STREAK_SND[i]);
            announce(255, 220, 0, "%s %s!", name, STREAK_TXT[i]);
            return;
        }
    }
    if (first) {
        play(0, "firstblood");
        announce(255, 40, 40, "%s drew FIRST BLOOD", name);
        return;
    }
    if (equal(weapon, "knife")) {
        play(0, "humiliation");
        announce(255, 255, 255, "%s knifed %s - HUMILIATION!", name, victimName);
        return;
    }
    if (headshot) {
        play(killer, "headshot");
        play(victim, "headshot");
    }
}
