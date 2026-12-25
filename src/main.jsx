import React, { useCallback, useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { createClient } from '@supabase/supabase-js';
import {
  Gavel, Users, UserPlus, LogOut, Play, Pause, RotateCcw, Download,
  Plus, Clock, Shield, RefreshCw, Trash2, Pencil, Save, Settings,
  Archive, Search, X, CalendarDays, AlertTriangle, ChevronDown, Shuffle, Loader2,
} from 'lucide-react';
import './style.css';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY;
const sb = supabaseUrl && supabaseAnonKey ? createClient(supabaseUrl, supabaseAnonKey) : null;
const DEFAULT_SETTINGS = {
  season_name: 'Society Auction', required_team_count: 5, max_players: 45,
  squad_size: 9, max_reauction_rounds: 2, default_purse: 50000, bid_increments: [1000, 2000, 5000]
};
const money = (value) => '₹' + Number(value || 0).toLocaleString('en-IN');
const dateTime = (value) => value ? new Date(value).toLocaleString() : '—';

function TeamLogo({ team, size = 38 }) {
  return team?.logo_url
    ? <img className="team-logo" src={team.logo_url} style={{ width: size, height: size }} alt={`${team.name} logo`} />
    : <div className="teammark" style={{ width: size, height: size, fontSize: size * .46 }}>{team?.name?.slice(0, 1).toUpperCase() || 'T'}</div>;
}

function App() {
  const [session, setSession] = useState(null);
  const [guestMode, setGuestMode] = useState(false);
  const [profile, setProfile] = useState(undefined);
  const [profiles, setProfiles] = useState([]);
  const [teams, setTeams] = useState([]);
  const [players, setPlayers] = useState([]);
  const [bids, setBids] = useState([]);
  const [auction, setAuction] = useState(null);
  const [settings, setSettings] = useState(DEFAULT_SETTINGS);
  const [archives, setArchives] = useState([]);
  const [auditLogs, setAuditLogs] = useState([]);
  const [tab, setTab] = useState('auction');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [fullName, setFullName] = useState('');
  const [teamId, setTeamId] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [teamSearch, setTeamSearch] = useState('');
  const [playerSearch, setPlayerSearch] = useState('');
  const [newTeam, setNewTeam] = useState({ name: '', captain: '', purse: '50000' });
  const [newPlayer, setNewPlayer] = useState({ name: '', base: '0', category: 'Player' });
  const [editingTeam, setEditingTeam] = useState(null);
  const [teamDraft, setTeamDraft] = useState({ name: '', captain: '', purse: '50000', captainProfileId: '' });
  const [editingPlayer, setEditingPlayer] = useState(null);
  const [playerDraft, setPlayerDraft] = useState({ name: '', category: 'Player', base: '0' });
  const [settingsDraft, setSettingsDraft] = useState({ ...DEFAULT_SETTINGS, incrementsText: '1000, 2000, 5000' });
  const [newSeasonName, setNewSeasonName] = useState('');
  const [lotteryRunning, setLotteryRunning] = useState(false);
  const [lotteryPlayerId, setLotteryPlayerId] = useState('');
  const [lotteryGender, setLotteryGender] = useState('');
  const [lotteryModalOpen, setLotteryModalOpen] = useState(false);
  const [lotteryModalError, setLotteryModalError] = useState('');
  const [lotteryResult, setLotteryResult] = useState(null);
  const noticeTimer = useRef(null);

  const isGuest = guestMode && !session;
  const isHost = profile?.role === 'host';
  const myTeam = teams.find((team) => team.id === profile?.team_id);
  const currentPlayer = players.find((player) => player.id === auction?.current_player_id);
  const soldPlayers = players.filter((player) => player.status === 'sold');
  const remainingPlayers = players.filter((player) => ['available', 'unsold', 'live'].includes(player.status));
  const lotteryCandidates = players.filter((player) => player.status === 'unsold' && !player.sold_to_team_id);
  const selectedLotteryPlayer = lotteryCandidates.find((player) => player.id === lotteryPlayerId) || lotteryCandidates[0] || null;
  const soldPlayersMissingGender = soldPlayers.filter((player) => !player.gender).length;
  const teamsMissingFemale = teams.filter((team) => !soldPlayers.some((player) => player.sold_to_team_id === team.id && player.gender === 'female'));
  const configuredTeamCount = Number(settings.required_team_count || DEFAULT_SETTINGS.required_team_count);
  const configuredMaxPlayers = Number(settings.max_players || DEFAULT_SETTINGS.max_players);
  const configuredSquadSize = Number(settings.squad_size || DEFAULT_SETTINGS.squad_size);
  const hasLotteryPool = players.some((player) => ['available', 'unsold', 'live'].includes(player.status) && !player.sold_to_team_id);
  const lotteryActive = auction?.status === 'lottery' && Boolean(auction?.lottery_active);
  const canStartLottery = isHost && hasLotteryPool && !lotteryActive;

  const say = useCallback((message) => {
    setNotice(message);
    if (noticeTimer.current) window.clearTimeout(noticeTimer.current);
    noticeTimer.current = window.setTimeout(() => setNotice(''), 5000);
  }, []);

  const refresh = useCallback(async ({ quiet = false } = {}) => {
    if (!sb || !session) return;
    if (!quiet) setRefreshing(true);
    try {
      const results = await Promise.all([
        sb.from('profiles').select('*').eq('id', session.user.id).maybeSingle(),
        sb.from('teams').select('*').order('created_at'),
        sb.from('players').select('*').order('created_at'),
        sb.from('bids').select('*,teams(name,logo_url)').order('created_at', { ascending: false }).limit(100),
        sb.from('auction_state').select('*').eq('id', 1).maybeSingle(),
        sb.from('auction_settings').select('*').eq('id', 1).maybeSingle(),
        sb.from('auction_archives').select('*').order('archived_at', { ascending: false })
      ]);
      const failed = results.find((result) => result.error);
      if (failed) throw failed.error;
      const [profileResult, teamResult, playerResult, bidResult, stateResult, settingsResult, archiveResult] = results;
      setProfile(profileResult.data || null);
      setTeams(teamResult.data || []);
      setPlayers(playerResult.data || []);
      setBids(bidResult.data || []);
      setAuction(stateResult.data || null);
      setSettings(settingsResult.data || DEFAULT_SETTINGS);
      setArchives(archiveResult.data || []);
      if (profileResult.data?.role === 'host') {
        const { data: profileRows, error: profilesError } = await sb.from('profiles').select('id,full_name,role,team_id').order('full_name');
        if (profilesError) throw profilesError;
        setProfiles(profileRows || []);
        const { data: auditRows, error: auditError } = await sb.from('auction_admin_audit').select('*').order('created_at', { ascending: false });
        if (auditError) throw auditError;
        setAuditLogs(auditRows || []);
      } else {
        setProfiles([]);
        setAuditLogs([]);
      }
    } catch (error) {
      console.error('Auction refresh failed:', error);
      if (!quiet) say(`Could not refresh auction data: ${error.message}`);
    } finally {
      if (!quiet) setRefreshing(false);
    }
  }, [session, say]);

  // Anonymous guest mode loads only public auction data. It never fetches profiles,
  // archives, or administrative audit records.
  const refreshGuest = useCallback(async ({ quiet = false } = {}) => {
    if (!sb || session || !guestMode) return;
    if (!quiet) setRefreshing(true);
    try {
      const results = await Promise.all([
        sb.from('teams').select('id,name,captain_name,purse,initial_purse,logo_url,created_at').order('created_at'),
        sb.from('players').select('id,name,category,base_price,status,sold_to_team_id,sold_price,created_at,reauction_count,gender').order('created_at'),
        sb.from('bids').select('id,player_id,team_id,amount,created_at,teams(name,logo_url)').order('created_at', { ascending: false }).limit(100),
        sb.from('auction_state').select('id,status,current_player_id,current_bid,highest_bidder_team_id,lottery_active,lottery_round,updated_at').eq('id', 1).maybeSingle(),
        sb.from('auction_settings').select('id,season_name,required_team_count,max_players,squad_size,max_reauction_rounds,default_purse,bid_increments').eq('id', 1).maybeSingle()
      ]);
      const failed = results.find((result) => result.error);
      if (failed) throw failed.error;
      const [teamResult, playerResult, bidResult, stateResult, settingsResult] = results;
      setProfile(null);
      setTeams(teamResult.data || []);
      setPlayers(playerResult.data || []);
      setBids(bidResult.data || []);
      setAuction(stateResult.data || null);
      setSettings(settingsResult.data || DEFAULT_SETTINGS);
      setProfiles([]);
      setArchives([]);
      setAuditLogs([]);
    } catch (error) {
      console.error('Guest auction refresh failed:', error);
      if (!quiet) say(`Could not load public auction data: ${error.message}`);
    } finally {
      if (!quiet) setRefreshing(false);
    }
  }, [session, guestMode, say]);

  useEffect(() => {
    if (!sb) return undefined;
    sb.auth.getSession().then(({ data, error }) => {
      if (error) say(error.message);
      setSession(data?.session || null);
    });
    const { data: { subscription } } = sb.auth.onAuthStateChange((_event, nextSession) => setSession(nextSession));
    return () => subscription.unsubscribe();
  }, [say]);

  useEffect(() => {
    if (!session) {
      setProfile(null);
      if (guestMode) {
        refreshGuest();
      } else {
        setPlayers([]);
        setBids([]);
        setAuction(null);
        setProfiles([]);
        setAuditLogs([]);
        setArchives([]);
        if (sb) sb.from('team_registration_list').select('id,name').order('name').then(({ data, error }) => {
          if (!error && data) setTeams(data);
        });
      }
      return;
    }
    setProfile(undefined);
    refresh();
  }, [session, guestMode, refresh, refreshGuest]);

  useEffect(() => {
    if (!sb || (!session && !guestMode)) return undefined;
    const refreshVisibleData = () => session ? refresh({ quiet: true }) : refreshGuest({ quiet: true });
    const channel = sb.channel('society-auction-live')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'teams' }, refreshVisibleData)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'players' }, refreshVisibleData)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'bids' }, refreshVisibleData)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'auction_state' }, refreshVisibleData)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'auction_settings' }, refreshVisibleData)
      .subscribe();
    return () => sb.removeChannel(channel);
  }, [session, guestMode, refresh, refreshGuest]);

  // The former unattended draw loop is intentionally replaced with a host
  // confirmation for each player. The backend still makes every eligibility
  // decision and performs the assignment atomically.
  useEffect(() => {
    if (!isHost || auction?.status !== 'lottery' || !auction?.lottery_active) {
      setLotteryModalOpen(false);
      return;
    }

    if (soldPlayersMissingGender > 0) {
      setLotteryModalOpen(false);
      return;
    }

    const currentSelectionIsPending = lotteryCandidates.some((player) => player.id === lotteryPlayerId);
    if (!currentSelectionIsPending && lotteryCandidates.length) {
      setLotteryPlayerId(lotteryCandidates[0].id);
      setLotteryGender(lotteryCandidates[0].gender || '');
      setLotteryModalError('');
    }
    setLotteryModalOpen(lotteryCandidates.length > 0);
  }, [isHost, auction?.status, auction?.lottery_active, soldPlayersMissingGender, players]);

  useEffect(() => {
    if (!settings) return;
    setSettingsDraft({
      season_name: settings.season_name || DEFAULT_SETTINGS.season_name,
      required_team_count: settings.required_team_count ?? DEFAULT_SETTINGS.required_team_count,
      max_players: settings.max_players ?? DEFAULT_SETTINGS.max_players,
      squad_size: settings.squad_size ?? DEFAULT_SETTINGS.squad_size,
      max_reauction_rounds: settings.max_reauction_rounds ?? DEFAULT_SETTINGS.max_reauction_rounds,
      default_purse: settings.default_purse ?? DEFAULT_SETTINGS.default_purse,
      incrementsText: (settings.bid_increments || DEFAULT_SETTINGS.bid_increments).join(', ')
    });
    setNewSeasonName(`${settings.season_name || 'Society Auction'} - Next Season`);
    setNewTeam((previous) => ({ ...previous, purse: String(settings.default_purse || DEFAULT_SETTINGS.default_purse) }));
  }, [settings]);

  async function runTask(task, successMessage) {
    setBusy(true);
    try {
      const { error } = await task();
      if (error) throw error;
      await refresh({ quiet: true });
      if (successMessage) say(successMessage);
      return true;
    } catch (error) {
      console.error(error);
      say(error.message || 'The operation could not be completed.');
      return false;
    } finally {
      setBusy(false);
    }
  }

  async function login(event) {
    event.preventDefault();
    if (!sb) return;
    await runTask(() => sb.auth.signInWithPassword({ email, password }), 'Signed in successfully.');
  }

  async function register(event) {
    event.preventDefault();
    if (!sb) return;
    if (!teamId) return say('Choose a team before registering.');
    setBusy(true);
    try {
      const { data, error } = await sb.auth.signUp({
        email, password,
        options: { data: { full_name: fullName, team_id: teamId } }
      });
      if (error) throw error;
      say(data.session ? 'Account created. You can now sign in.' : 'Account created. Check your email to confirm, then sign in.');
    } catch (error) {
      say(error.message);
    } finally {
      setBusy(false);
    }
  }

  async function addTeam(event) {
    event.preventDefault();
    const purse = Number(newTeam.purse);
    if (!newTeam.name.trim() || !newTeam.captain.trim() || purse <= 0) return say('Enter valid team details and purse.');
    const ok = await runTask(
      () => sb.rpc('add_auction_team', { p_name: newTeam.name, p_captain_name: newTeam.captain, p_initial_purse: purse }),
      'Team added.'
    );
    if (ok) setNewTeam({ name: '', captain: '', purse: String(settings.default_purse || 50000) });
  }

  function beginTeamEdit(team) {
    setEditingTeam(team.id);
    setTeamDraft({ name: team.name, captain: team.captain_name, purse: String(team.initial_purse), captainProfileId: profiles.find((item) => item.team_id === team.id)?.id || '' });
  }

  async function saveTeam(event) {
    event.preventDefault();
    if (!editingTeam) return;
    const ok = await runTask(async () => {
      const teamUpdate = await sb.rpc('update_auction_team', {
        p_team_id: editingTeam,
        p_name: teamDraft.name,
        p_captain_name: teamDraft.captain,
        p_initial_purse: Number(teamDraft.purse)
      });
      if (teamUpdate.error) return teamUpdate;
      return sb.rpc('assign_team_captain', {
        p_team_id: editingTeam,
        p_profile_id: teamDraft.captainProfileId || null
      });
    }, 'Team details and captain assignment updated.');
    if (ok) setEditingTeam(null);
  }

  async function deleteTeam(team) {
    if (!window.confirm(`Delete ${team.name}? Its captain account will be unassigned, players bought by this team will return to the available pool, and team-related bids/sales will be removed. A snapshot will be kept in the host audit log.`)) return;
    await runTask(() => sb.rpc('delete_auction_team', { p_team_id: team.id }), `${team.name} deleted.`);
  }

  async function uploadTeamLogo(team, file) {
    if (!file) return;
    if (!file.type.startsWith('image/')) return say('Choose an image file.');
    if (file.size > 3 * 1024 * 1024) return say('Logo must be smaller than 3 MB.');
    setBusy(true);
    try {
      const safeName = file.name.replace(/[^a-zA-Z0-9._-]/g, '_');
      const path = `${team.id}/${Date.now()}-${safeName}`;
      const { error: uploadError } = await sb.storage.from('team-logos').upload(path, file, { upsert: true });
      if (uploadError) throw uploadError;
      const { data } = sb.storage.from('team-logos').getPublicUrl(path);
      const { error } = await sb.rpc('set_team_logo', { p_team_id: team.id, p_logo_url: data.publicUrl });
      if (error) throw error;
      await refresh({ quiet: true });
      say(`${team.name} logo updated.`);
    } catch (error) {
      say(error.message);
    } finally {
      setBusy(false);
    }
  }

  async function addPlayer(event) {
    event.preventDefault();
    const baseInput = String(newPlayer.base ?? '').trim();
    const basePrice = Number(baseInput);
    if (!newPlayer.name.trim() || baseInput === '' || !Number.isSafeInteger(basePrice) || basePrice < 0) return say('Enter a player name and a whole-number base price of zero or more.');
    const ok = await runTask(() => sb.rpc('add_auction_player', {
      p_name: newPlayer.name, p_category: newPlayer.category, p_base_price: basePrice
    }), 'Player registered.');
    if (ok) setNewPlayer({ name: '', base: '0', category: 'Player' });
  }

  function beginPlayerEdit(player) {
    setEditingPlayer(player.id);
    setPlayerDraft({ name: player.name, category: player.category || 'Player', base: String(player.base_price) });
  }

  async function savePlayer(event) {
    event.preventDefault();
    if (!editingPlayer) return;
    const baseInput = String(playerDraft.base ?? '').trim();
    const basePrice = Number(baseInput);
    if (!playerDraft.name.trim() || baseInput === '' || !Number.isSafeInteger(basePrice) || basePrice < 0) return say('Enter a player name and a whole-number base price of zero or more.');
    const ok = await runTask(() => sb.rpc('update_auction_player', {
      p_player_id: editingPlayer,
      p_name: playerDraft.name,
      p_category: playerDraft.category,
      p_base_price: basePrice
    }), 'Player details updated.');
    if (ok) setEditingPlayer(null);
  }

  async function deletePlayer(player) {
    const extra = player.status === 'sold'
      ? ' The sale amount will be refunded to the purchasing team and the sale/bid rows will be removed.'
      : ' Any bids for this player will be removed.';
    if (!window.confirm(`Permanently delete ${player.name}?${extra} A before-delete snapshot will be saved in the host audit log.`)) return;
    await runTask(() => sb.rpc('delete_auction_player', { p_player_id: player.id }), `${player.name} deleted.`);
  }

  async function setPlayerGender(player, gender) {
    const normalizedGender = gender || null;
    await runTask(
      () => sb.rpc('set_auction_player_gender', {
        p_player_id: player.id,
        p_gender: normalizedGender
      }),
      `${player.name} gender updated.`
    );
  }

  async function confirmLotteryAssignment() {
    const player = lotteryCandidates.find((item) => item.id === lotteryPlayerId);
    if (!player) return setLotteryModalError('Choose a pending player before continuing.');
    if (!['male', 'female'].includes(lotteryGender)) return setLotteryModalError('Select Male or Female before confirming.');

    setLotteryRunning(true);
    setLotteryModalError('');
    try {
      const { data, error } = await sb.rpc('run_unsold_lottery_round', {
        p_player_id: player.id,
        p_gender: lotteryGender
      });
      if (error) throw error;

      await refresh({ quiet: true });

      if (!data?.assigned) {
        const message = data?.message || 'The player could not be assigned. No database changes were made.';
        setLotteryModalError(message);
        say(message);
        return;
      }

      setLotteryResult({
        player_name: data.player_name,
        team_name: data.team_name,
        gender: data.gender,
        price: data.price
      });

      if (data.message) say(data.message.includes('WARNING:')
        ? data.message
        : `Lottery Result: ${data.player_name} successfully assigned to ${data.team_name}.`);

      if (data.active) {
        const { data: pendingPlayers, error: pendingError } = await sb
          .from('players')
          .select('id,name,base_price,gender,created_at')
          .eq('status', 'unsold')
          .is('sold_to_team_id', null)
          .order('created_at', { ascending: true })
          .limit(500);
        if (pendingError) {
          setLotteryModalOpen(false);
          say(`Lottery assignment saved for ${data.player_name} to ${data.team_name}. The next player list could not load; refresh the page to continue.`);
          return;
        }
        const nextPlayer = pendingPlayers?.[0];
        if (nextPlayer) {
          setLotteryPlayerId(nextPlayer.id);
          setLotteryGender(nextPlayer.gender || '');
          setLotteryModalError('');
          setLotteryModalOpen(true);
        } else {
          setLotteryModalOpen(false);
        }
      } else {
        setLotteryModalOpen(false);
      }
    } catch (error) {
      console.error('Smart lottery assignment failed:', error);
      setLotteryModalError(error.message || 'Lottery assignment failed. No changes were committed.');
      say(`Lottery assignment failed: ${error.message || 'No changes were committed.'}`);
    } finally {
      setLotteryRunning(false);
    }
  }

  async function placeBid(increment) {
    if (!myTeam || !auction) return;
    const amount = Number(auction.current_bid || currentPlayer?.base_price || 0) + Number(increment);
    await runTask(() => sb.rpc('place_bid', { p_team_id: myTeam.id, p_amount: amount }), `Bid placed: ${money(amount)}.`);
  }

  async function closeLot(sold) {
    if (!currentPlayer) return;
    await runTask(() => sb.rpc('close_lot', { p_sold: sold }), sold ? 'Player sold. Next player nominated.' : 'Player marked unsold. Continuing auction or starting the lottery.');
  }

  async function startAuction() {
    if (auction?.status === 'lottery') return startLotteryNow();
    await runTask(() => sb.rpc('start_auction'), 'Auction started or resumed.');
  }

  async function startLotteryNow() {
    if (!hasLotteryPool) return say('There are no remaining players to assign.');
    if (soldPlayersMissingGender > 0) {
      return say(`Set Male/Female for all ${soldPlayersMissingGender} already-sold player(s) in Player Pool before starting the lottery.`);
    }
    const isResume = auction?.status === 'lottery';
    if (!isResume) {
      const activeLotWarning = currentPlayer
        ? ` The current player (${currentPlayer.name}) will be marked unsold and the current lot will be closed; its bids will not count as a sale.`
        : '';
      const confirmed = window.confirm(
        `Start the smart unsold-player lottery now?${activeLotWarning} This skips any remaining re-auction passes and moves all remaining available/unsold players into the lottery pool. You will confirm each player's gender; the backend automatically selects a team while protecting female-player slots, squad capacity and purse.`
      );
      if (!confirmed) return;
    }
    await runTask(
      () => sb.rpc('start_unsold_lottery'),
      isResume ? 'Unsold-player lottery resumed.' : 'Unsold-player lottery started by host.'
    );
  }

  async function stopUnsoldLottery() {
    await runTask(() => sb.rpc('stop_unsold_lottery'), 'Lottery stopped by host. You can resume it any time.');
  }

  async function pauseAuction() {
    await runTask(() => sb.rpc('pause_auction'), 'Auction paused.');
  }

  async function undoLastSale() {
    if (!window.confirm('Undo the most recent active sale and refund that team?')) return;
    await runTask(() => sb.rpc('undo_last_sale'), 'Last sale reversed.');
  }

  async function restartAuction() {
    if (!window.confirm('Restart this auction? Current bids and sales will be archived, then cleared. The registered teams and players will remain; player statuses and team purses will reset.')) return;
    const ok = await runTask(() => sb.rpc('restart_auction'), 'Auction restarted. Current bids and sales were cleared; the roster was retained.');
    if (ok) setLotteryResult(null);
  }

  async function startNewSeason(event) {
    event.preventDefault();
    if (!newSeasonName.trim()) return say('Enter a season name.');
    if (!window.confirm(`Start ${newSeasonName}? The current season will be archived, all current players/bids/sales will be removed, and teams/captain accounts will be retained.`)) return;
    const ok = await runTask(() => sb.rpc('start_new_auction_season', { p_season_name: newSeasonName }), 'New season created. Add the new season player list to begin.');
    if (ok) {
      setLotteryResult(null);
      setTab('manage');
    }
  }

  async function deleteArchive(archive) {
    const snapshot = archive.snapshot || {};
    const label = snapshot.season_name || 'this archived auction';
    if (!window.confirm(`Permanently delete ${label} from Archived auctions and seasons? This only removes the saved archive snapshot; current auction data will not change.`)) return;
    await runTask(() => sb.rpc('delete_auction_archive', { p_archive_id: archive.id }), 'Archived auction deleted.');
  }

  async function deleteAuditEntry(entry) {
    const itemName = entry.snapshot?.player?.name || entry.snapshot?.team?.name || entry.entity_id || 'this audit entry';
    if (!window.confirm(`Permanently delete the host action audit entry for ${itemName}? This cannot be undone.`)) return;
    await runTask(() => sb.rpc('delete_auction_audit_entry', { p_audit_id: entry.id }), 'Host audit entry deleted.');
  }

  async function clearAllHistory() {
    if (!archives.length && !auditLogs.length) return say('There is no archived or audit history to clear.');
    const confirmed = window.confirm(
      `Permanently delete ALL ${archives.length} archived auction/season records and ALL ${auditLogs.length} host action audit records?

This does not change the active auction, teams, players, bids, sales, purses, or captain accounts. This action cannot be undone. Download anything you need to keep before continuing.`
    );
    if (!confirmed) return;
    await runTask(() => sb.rpc('clear_auction_history'), 'All archived auctions, seasons and host action audit records have been permanently deleted.');
  }

  async function saveAuctionSettings(event) {
    event.preventDefault();
    const incrementTokens = settingsDraft.incrementsText.split(',').map((item) => item.trim()).filter(Boolean);
    const increments = incrementTokens.map(Number);
    if (!increments.length || increments.some((item) => !Number.isSafeInteger(item) || item <= 0) || new Set(increments).size !== increments.length) {
      return say('Enter 1–8 unique, positive whole-number bid increments.');
    }
    await runTask(() => sb.rpc('update_auction_settings', {
      p_season_name: settingsDraft.season_name,
      p_required_team_count: Number(settingsDraft.required_team_count),
      p_max_players: Number(settingsDraft.max_players),
      p_squad_size: Number(settingsDraft.squad_size),
      p_max_reauction_rounds: 2,
      p_default_purse: Number(settingsDraft.default_purse),
      p_bid_increments: increments
    }), 'Auction settings saved.');
  }

  function exportCSV() {
    const rows = [
      ['Season', settings.season_name], [],
      ['Team', 'Captain', 'Player', 'Price'],
      ...teams.flatMap((team) => soldPlayers.filter((player) => player.sold_to_team_id === team.id)
        .map((player) => [team.name, team.captain_name, player.name, player.sold_price]))
    ];
    const csv = rows.map((row) => row.map((value) => `"${String(value ?? '').replaceAll('"', '""')}"`).join(',')).join('\r\n');
    const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8;' }));
    const anchor = document.createElement('a');
    anchor.href = url;
    anchor.download = `${(settings.season_name || 'society-auction').toLowerCase().replace(/[^a-z0-9]+/g, '-')}-results.csv`;
    anchor.click();
    URL.revokeObjectURL(url);
  }

  if (!sb) {
    return <div className="setup"><div className="brand"><img className="brand-logo" src="/ppl-season-2-logo.jpg" alt="Society auction"/><span>SOCIETY <b>AUCTION</b></span></div><h1>Connect your auction database</h1><p>Copy <code>.env.example</code> to <code>.env</code>, add your Supabase project URL and publishable/anon key, then deploy the same two variables in Vercel.</p><ol><li>Run <code>supabase/schema.sql</code> once on a fresh Supabase project.</li><li>Run <code>supabase/annual_auction_upgrade.sql</code>.</li><li>Run <code>supabase/auction_features_upgrade.sql</code>.</li><li>Set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code>.</li></ol></div>;
  }

  if (!session && !guestMode) {
    return <main className="auth"><div className="brand authbrand"><img className="hero-logo" src="/ppl-season-2-logo.jpg" alt="Society auction"/><span>CRICKET TOURNAMENT AUCTION</span></div><section className="authcard"><div className="eyebrow">SOCIETY AUCTION MANAGEMENT</div><h1>Build your winning squad.</h1><p>Sign in to enter the live auction workspace.</p><form onSubmit={login}><label>Email<input type="email" value={email} onChange={(event) => setEmail(event.target.value)} autoComplete="username" required/></label><label>Password<input type="password" value={password} onChange={(event) => setPassword(event.target.value)} autoComplete="current-password" required/></label><button className="primary" disabled={busy}>{busy ? 'Please wait…' : 'Sign in'}</button></form><button className="secondary guest-entry" type="button" onClick={() => { setTab('auction'); setGuestMode(true); }}>Continue as Guest · View Only</button><p className="guest-hint">No account required. Guests can view the auction but cannot bid or make changes.</p><details><summary>New captain? Create an account</summary><form onSubmit={register}><label>Your name<input value={fullName} onChange={(event) => setFullName(event.target.value)} required/></label><label>Choose your team<select value={teamId} onChange={(event) => setTeamId(event.target.value)} required><option value="">Select team</option>{teams.map((team) => <option key={team.id} value={team.id}>{team.name}</option>)}</select></label><label>Email<input type="email" value={email} onChange={(event) => setEmail(event.target.value)} autoComplete="username" required/></label><label>Password<input type="password" minLength="8" value={password} onChange={(event) => setPassword(event.target.value)} autoComplete="new-password" required/></label><button className="secondary" disabled={busy}>Register as captain</button></form></details></section><small>{settings.season_name?.toUpperCase()}</small><footer className="auth-footer">Developed by Patel's · © 2027 Patel's Development Team. All rights reserved.</footer>{notice && <div className="toast">{notice}</div>}</main>;
  }

  if (session && profile === undefined) return <div className="loading">Loading your auction profile…</div>;
  if (session && profile === null) return <div className="loading"><h2>Profile not found</h2><p>This account has no auction profile. Ask the host to check its Supabase profile record.</p><button className="secondary" onClick={() => sb.auth.signOut()}>Sign out</button></div>;

  const pageTitles = { auction: 'Live Auction', teams: 'Teams & Purse', players: 'Player Pool', history: 'Auction History', manage: 'Auction Control' };
  const playerPoolPrice = (player) => Number(player.status === 'sold' ? (player.sold_price ?? player.base_price ?? 0) : (player.base_price ?? 0));
  const filteredPlayers = players
    .filter((player) => `${player.name} ${player.category} ${player.status}`.toLowerCase().includes(playerSearch.toLowerCase()))
    .sort((a, b) => playerPoolPrice(b) - playerPoolPrice(a) || a.name.localeCompare(b.name));
  const currentPlayerBids = currentPlayer ? bids.filter((bid) => bid.player_id === currentPlayer.id) : [];
  const filteredTeams = teams.filter((team) => `${team.name} ${team.captain_name}`.toLowerCase().includes(teamSearch.toLowerCase()));
  const canStart = isHost && teams.length === configuredTeamCount && players.length > 0 && players.length <= configuredMaxPlayers;

  return <div className="app">
    <header>
      <div className="brand"><img className="brand-logo" src="/ppl-season-2-logo.jpg" alt="Society auction"/><span>{settings.season_name || 'SOCIETY'} <b>AUCTION</b></span></div>
      <div className={`live ${auction?.status === 'live' || (auction?.status === 'lottery' && auction?.lottery_active) ? 'is-live' : ''}`}><i/> {auction?.status === 'lottery' ? (auction?.lottery_active ? 'UNSOLD LOTTERY' : 'LOTTERY PAUSED') : (auction?.status === 'live' ? 'LIVE AUCTION' : (auction?.status?.toUpperCase() || 'NOT STARTED'))}</div>
      <div className="user"><span>{isGuest ? 'GUEST · VIEW ONLY' : (profile?.full_name || session?.user?.email)}</span><button className="iconbtn" title={isGuest ? 'Exit guest view' : 'Sign out'} onClick={() => isGuest ? setGuestMode(false) : sb.auth.signOut()}><LogOut size={17}/></button></div>
    </header>

    <div className="shell">
      <aside>
        <div className="side-label">WORKSPACE</div>
        {[
          ['auction', Gavel, 'Live Auction'], ['teams', Users, 'Teams & Purse'],
          ['players', UserPlus, 'Player Pool'], ['history', Clock, 'Auction History']
        ].map(([id, Icon, label]) => <button key={id} className={tab === id ? 'nav active' : 'nav'} onClick={() => setTab(id)}><Icon size={18}/>{label}</button>)}
        {isHost && <><div className="side-label">HOST CONTROL</div><button className={tab === 'manage' ? 'nav active' : 'nav'} onClick={() => setTab('manage')}><Shield size={18}/>Manage Auction</button></>}
        <div className="sidebottom"><span>{isGuest ? 'PUBLIC ACCESS' : 'Signed in as'}</span><b>{isGuest ? 'GUEST · VIEW ONLY' : (isHost ? 'HOST' : myTeam?.name || 'CAPTAIN')}</b><button className="nav" onClick={() => isGuest ? setGuestMode(false) : sb.auth.signOut()}><LogOut size={17}/> {isGuest ? 'Back to sign in' : 'Sign out'}</button></div>
      </aside>

      <main className="content">
        <div className="pagehead"><div><div className="eyebrow">{settings.season_name?.toUpperCase()} / {isGuest ? 'PUBLIC READ-ONLY VIEW' : 'AUCTION WORKSPACE'}</div><h1>{pageTitles[tab]}</h1><p>{teams.length} of {configuredTeamCount} configured teams · {players.length} of {configuredMaxPlayers} player slots registered</p></div><button className="secondary" onClick={() => isGuest ? refreshGuest() : refresh()} disabled={refreshing}><RefreshCw size={16} className={refreshing ? 'spin' : ''}/>{refreshing ? 'Refreshing…' : 'Refresh'}</button></div>

        <div className="stats">
          <div><span>REGISTERED PLAYERS</span><b>{players.length}<small>/{configuredMaxPlayers}</small></b></div>
          <div><span>PLAYERS SOLD</span><b>{soldPlayers.length}</b></div>
          <div><span>AVAILABLE / UNSOLD</span><b>{remainingPlayers.length}</b></div>
          <div><span>TEAMS</span><b>{teams.length}<small>/{configuredTeamCount}</small></b></div>
        </div>

        {tab === 'auction' && <>
          {lotteryResult && <div className="lottery-result"><b>Latest Lottery Result</b><span>{lotteryResult.player_name} successfully assigned to <strong>{lotteryResult.team_name}</strong>.</span><small>{lotteryResult.gender === 'female' ? 'Female' : 'Male'} player · {money(lotteryResult.price)} · Team counts refreshed live</small></div>}
          {isHost && auction?.status === 'lottery' && soldPlayersMissingGender > 0 && <p className="warning-note lottery-warning"><AlertTriangle size={15}/> Before the next lottery draw, set Male/Female for all {soldPlayersMissingGender} already-sold player(s) in the Player Pool. Unknown genders cannot count toward a team's female-player requirement.</p>}
          {auction?.status === 'completed' && teamsMissingFemale.length > 0 && <p className="warning-note lottery-warning"><AlertTriangle size={15}/> Final roster check: {teamsMissingFemale.map((team) => team.name).join(', ')} still {teamsMissingFemale.length === 1 ? 'needs' : 'need'} at least one recorded female player. {soldPlayersMissingGender > 0 ? `Set the gender for the ${soldPlayersMissingGender} unclassified sold player(s) in Player Pool to verify the final roster.` : 'No remaining player is available to satisfy the rule; the auction is completed but the female-player requirement is not met.'}</p>}
          {auction?.status === 'lottery' && !auction?.lottery_active && !hasLotteryPool && teamsMissingFemale.length > 0 && <p className="warning-note lottery-warning"><AlertTriangle size={15}/> Lottery finished without enough recorded female players: {teamsMissingFemale.map((team) => team.name).join(', ')} still need at least one female player. No player was assigned in violation of squad capacity or purse rules.</p>}
          <section className="auctiongrid">
            <div className="panel lot">
              <div className="paneltop"><span className="eyebrow">NOW UP FOR AUCTION</span><span className="pill">{auction?.status === 'lottery' ? (auction?.lottery_active ? '● LOTTERY RUNNING' : 'LOTTERY PAUSED') : (auction?.status === 'live' ? '● BIDDING OPEN' : `AUCTION ${auction?.status?.toUpperCase() || 'SETUP'}`)}</span></div>
              {currentPlayer ? <>
                <div className="player-no">PLAYER ON THE BLOCK</div><h2>{currentPlayer.name}</h2><div className="category">{currentPlayer.category || 'Player'} · Base price {money(currentPlayer.base_price)}</div>
                <div className="bidbox"><span>CURRENT HIGHEST BID</span><strong>{money(auction?.current_bid)}</strong><small>{teams.find((team) => team.id === auction?.highest_bidder_team_id)?.name || 'No bids yet'}</small></div>
                {!isHost && myTeam && <div className="bidcontrols bid-options"><span className="muted">Choose your increase</span>{(settings.bid_increments || DEFAULT_SETTINGS.bid_increments).map((step) => {
                  const amount = Number(auction.current_bid || currentPlayer.base_price) + Number(step);
                  const squadCount = players.filter((player) => player.sold_to_team_id === myTeam.id).length;
                  const canBid = auction.status === 'live' && amount <= Number(myTeam.purse) && squadCount < configuredSquadSize && auction.highest_bidder_team_id !== myTeam.id;
                  return <button className="primary" key={step} onClick={() => placeBid(step)} disabled={busy || !canBid}>+{money(step)} <small>{money(amount)}</small></button>;
                })}{auction.highest_bidder_team_id === myTeam.id && <small className="muted bid-wait">Another team must bid before your next turn.</small>}</div>}
                {isHost && <div className="hostlot"><button className="primary" disabled={busy || !auction?.highest_bidder_team_id} onClick={() => closeLot(true)}>SOLD</button><button className="danger" disabled={busy} onClick={() => closeLot(false)}>UNSOLD</button><button className="secondary" disabled={busy || !hasLotteryPool} onClick={startLotteryNow}><Shuffle size={15}/> Start Lottery Now</button></div>}
              </> : <div className="empty"><Gavel size={34}/><h2>No player on the block</h2><p>{auction?.status === 'lottery' ? `Unsold-player lottery ${auction?.lottery_active ? 'is waiting for the host to confirm the next player gender' : 'is paused'}. Assignments completed: ${auction?.lottery_round || 0}.` : (isHost ? 'Use Start / Resume in Host Controls to draw a random registered player.' : 'Waiting for the host to nominate the next player.')}</p>{isHost && auction?.status === 'lottery' && auction?.lottery_active && <button className="danger" onClick={stopUnsoldLottery} disabled={busy}>Pause lottery</button>}{isHost && auction?.status === 'lottery' && !auction?.lottery_active && hasLotteryPool && <button className="primary" onClick={startLotteryNow} disabled={busy}>Resume lottery</button>}{isHost && auction?.status !== 'lottery' && canStartLottery && <button className="secondary" onClick={startLotteryNow} disabled={busy}><Shuffle size={15}/> Start lottery now</button>}</div>}
            </div>
            <div className="panel teamslive"><div className="paneltop"><h3>Live team standings</h3><span className="muted">UPDATING LIVE</span></div>{teams.map((team) => <div className="teamrow" key={team.id}><TeamLogo team={team}/><div className="teaminfo"><b>{team.name}</b><small>{team.captain_name} · {players.filter((player) => player.sold_to_team_id === team.id).length}/{configuredSquadSize} players · {soldPlayers.filter((player) => player.sold_to_team_id === team.id && player.gender === 'female').length} female</small></div><div className="teamcash"><b>{money(team.purse)}</b><small>remaining</small></div></div>)}</div>
          </section>
          <section className="panel"><div className="paneltop"><h3>Recent bids</h3><span className="muted">LATEST ACTIVITY</span></div>{currentPlayerBids.length ? currentPlayerBids.slice(0, 10).map((bid) => <div className="activity" key={bid.id}><span>{bid.teams?.name || 'Team'}</span><b>{money(bid.amount)}</b><small>{new Date(bid.created_at).toLocaleTimeString()}</small></div>) : <p className="muted">{currentPlayer ? 'No bids for this player yet.' : 'Bid history clears for each new player. Waiting for the next player.'}</p>}</section>
        </>}

        {tab === 'teams' && <>
          <div className="searchline"><label><Search size={16}/><input value={teamSearch} onChange={(event) => setTeamSearch(event.target.value)} placeholder="Search teams or captains"/></label><span>{teams.length} teams</span></div>
          <div className="teamcards">{filteredTeams.map((team) => <section className="panel teamcard" key={team.id}>
            <div className="paneltop"><div className="team-title"><TeamLogo team={team} size={44}/><div><h3>{team.name}</h3><small>{team.captain_name}</small></div></div><span className="pill">{players.filter((player) => player.sold_to_team_id === team.id).length}/{configuredSquadSize} PLAYERS · {soldPlayers.filter((player) => player.sold_to_team_id === team.id && player.gender === 'female').length} FEMALE</span></div>
            <div className="purse">{money(team.purse)}<small>remaining purse · starting {money(team.initial_purse)}</small></div><div className="meter"><i style={{ width: `${Math.max(0, Math.min(100, 100 * Number(team.purse) / Math.max(1, Number(team.initial_purse))))}%` }}/></div>
            {players.filter((player) => player.sold_to_team_id === team.id).map((player) => <div className="squadrow" key={player.id}><span>{player.name}<small className="gender-tag">{player.gender ? player.gender : 'Gender not set'}</small></span><b>{money(player.sold_price)}</b></div>)}
            {!players.some((player) => player.sold_to_team_id === team.id) && <p className="muted">No players purchased yet.</p>}
            {(isHost || myTeam?.id === team.id) && <label className="logo-upload"><span>Upload {isHost ? 'team' : 'your team'} logo</span><input type="file" accept="image/png,image/jpeg,image/webp" onChange={(event) => uploadTeamLogo(team, event.target.files?.[0])} disabled={busy}/></label>}
            {isHost && <div className="row-actions"><button className="secondary" disabled={!!auction?.current_player_id} onClick={() => beginTeamEdit(team)}><Pencil size={15}/> Edit team</button><button className="danger" disabled={busy || !!auction?.current_player_id} onClick={() => deleteTeam(team)}><Trash2 size={15}/> Delete team</button></div>}
            {editingTeam === team.id && <form className="edit-form" onSubmit={saveTeam}><div className="form-grid"><label>Team name<input value={teamDraft.name} onChange={(event) => setTeamDraft({ ...teamDraft, name: event.target.value })} required/></label><label>Captain name<input value={teamDraft.captain} onChange={(event) => setTeamDraft({ ...teamDraft, captain: event.target.value })} required/></label><label>Starting purse (₹)<input type="number" min="1" value={teamDraft.purse} onChange={(event) => setTeamDraft({ ...teamDraft, purse: event.target.value })} required/></label><label>Captain login account<select value={teamDraft.captainProfileId} onChange={(event) => setTeamDraft({ ...teamDraft, captainProfileId: event.target.value })}><option value="">No account assigned</option>{profiles.filter((item) => item.role === 'captain' && (!item.team_id || item.team_id === team.id)).map((item) => <option key={item.id} value={item.id}>{item.full_name}</option>)}</select></label></div><p className="muted">Purse remaining is recalculated from active sales. It cannot be set below total purchases. You can assign an existing unassigned captain login.</p><div className="row-actions"><button className="primary" disabled={busy}><Save size={15}/> Save changes</button><button type="button" className="secondary" onClick={() => setEditingTeam(null)}><X size={15}/> Cancel</button></div></form>}
          </section>)}</div>
        </>}

        {tab === 'players' && <section className="panel">
          <div className="paneltop"><div><h3>Player registration</h3><p className="muted">Every player can be deleted by the host. Sold-player deletion refunds the purchasing team.</p></div><span className="muted">{players.length}/{configuredMaxPlayers}</span></div>
          {isHost && auction?.status === 'lottery' && soldPlayersMissingGender > 0 && <p className="warning-note lottery-warning"><AlertTriangle size={15}/> Set Male/Female for all {soldPlayersMissingGender} already-sold player(s) here before the first lottery assignment. Unknown genders cannot count toward a team's female-player requirement.</p>}
          {isHost && auction?.status === 'completed' && soldPlayersMissingGender > 0 && <p className="warning-note lottery-warning"><AlertTriangle size={15}/> Set Male/Female for all {soldPlayersMissingGender} unclassified sold player(s) to verify the final female-player requirement.</p>}
          <div className="searchline"><label><Search size={16}/><input value={playerSearch} onChange={(event) => setPlayerSearch(event.target.value)} placeholder="Search players, categories or status"/></label><span>{filteredPlayers.length} shown</span></div>
          <div className="playerrow playerrow-head"><span>#</span><b>Player</b><span>Price</span><span>Status</span><span>Gender</span><span>Team</span><span>Actions</span></div>
          {filteredPlayers.map((player, index) => <React.Fragment key={player.id}>
            <div className="playerrow"><span className="num">{String(index + 1).padStart(2, '0')}</span><b>{player.name}</b><span>{money(playerPoolPrice(player))}</span><span className={`status ${player.status}`}>{player.status}</span>{isHost ? <select className="gender-select" aria-label={`Gender for ${player.name}`} title={`Set gender for ${player.name}`} value={player.gender || ''} onChange={(event) => setPlayerGender(player, event.target.value)} disabled={busy || (player.status === 'sold' && Boolean(player.gender) && Number(auction?.lottery_round || 0) > 0)}><option value="">Set gender</option><option value="male">Male</option><option value="female">Female</option></select> : <span className="gender-label">{player.gender || 'Not set'}</span>}<small>{teams.find((team) => team.id === player.sold_to_team_id)?.name || '—'}</small>{isHost ? <div className="row-actions compact"><button className="iconbtn" title="Edit player" disabled={busy || player.status === 'sold' || auction?.current_player_id === player.id} onClick={() => beginPlayerEdit(player)}><Pencil size={16}/></button><button className="iconbtn danger-icon" title="Delete player" disabled={busy} onClick={() => deletePlayer(player)}><Trash2 size={16}/></button></div> : <span/>}</div>
            {editingPlayer === player.id && <form className="edit-form player-edit" onSubmit={savePlayer}><div className="form-grid"><label>Player name<input value={playerDraft.name} onChange={(event) => setPlayerDraft({ ...playerDraft, name: event.target.value })} required/></label><label>Category<input value={playerDraft.category} onChange={(event) => setPlayerDraft({ ...playerDraft, category: event.target.value })}/></label><label>Base price (₹)<input type="number" min="0" step="1" value={playerDraft.base} onChange={(event) => setPlayerDraft({ ...playerDraft, base: event.target.value })} required/></label></div><div className="row-actions"><button className="primary" disabled={busy}><Save size={15}/> Save</button><button type="button" className="secondary" onClick={() => setEditingPlayer(null)}>Cancel</button></div></form>}
          </React.Fragment>)}
          {!filteredPlayers.length && <p className="muted">No players match your search.</p>}
        </section>}

        {tab === 'history' && <>
          <section className="panel"><div className="paneltop"><h3>Current season sales</h3>{!isGuest && <button className="secondary" onClick={exportCSV}><Download size={15}/> Export CSV</button>}</div>{soldPlayers.length ? soldPlayers.map((player) => <div className="activity" key={player.id}><span>{player.name} <small>→ {teams.find((team) => team.id === player.sold_to_team_id)?.name}</small></span><b>{money(player.sold_price)}</b></div>) : <p className="muted">No completed sales in the current auction run.</p>}</section>
          {isHost && <section className="panel history-cleanup">
            <div className="paneltop"><div><h3><Trash2 size={17}/> History cleanup</h3><p className="muted">Clear all archived auctions, seasons and host action audit records together. Active auction data is not affected.</p></div>
              <button className="danger" onClick={clearAllHistory} disabled={busy || (!archives.length && !auditLogs.length)}><Trash2 size={15}/> Clear all old history</button>
            </div>
            <p className="history-counts"><span>{archives.length} archived auctions/seasons</span><span>{auditLogs.length} host audit records</span></p>
          </section>}
          {isHost && <section className="panel"><div className="paneltop"><h3><Archive size={17}/> Archived auctions and seasons</h3><span className="muted">HOST ONLY · {archives.length} RECORDS</span></div>{archives.length ? archives.map((archive) => {
            const snapshot = archive.snapshot || {};
            const archivedPlayers = snapshot.players || [];
            const archivedSales = snapshot.sales || [];
            return <details className="archive-item" key={archive.id}><summary><span><b>{snapshot.season_name || 'Auction archive'}</b><small>{snapshot.archive_type === 'new_season' ? 'New season archive' : 'Auction restart archive'} · {dateTime(archive.archived_at)}</small></span><span>{archivedPlayers.length} players · {archivedSales.filter((sale) => !sale.reversed_at).length} active sales <ChevronDown size={15}/></span></summary><div className="archive-details"><p>Teams: {(snapshot.teams || []).length} · Players: {archivedPlayers.length} · Bid records: {(snapshot.bids || []).length}</p><div className="row-actions"><button className="secondary" onClick={() => { const url = URL.createObjectURL(new Blob([JSON.stringify(snapshot, null, 2)], { type: 'application/json' })); const anchor = document.createElement('a'); anchor.href = url; anchor.download = `auction-archive-${archive.id}.json`; anchor.click(); URL.revokeObjectURL(url); }}><Download size={14}/> Download archive JSON</button><button className="danger" onClick={() => deleteArchive(archive)} disabled={busy}><Trash2 size={14}/> Delete this archive</button></div></div></details>;
          }) : <p className="muted">Archives will appear here after the first restart or new season.</p>}</section>}
          {isHost && <section className="panel"><div className="paneltop"><h3><Shield size={17}/> Host action audit</h3><span className="muted">{auditLogs.length} RECORDS</span></div>{auditLogs.length ? auditLogs.map((entry) => {
            const itemName = entry.snapshot?.player?.name || entry.snapshot?.team?.name || entry.entity_id;
            return <div className="audit-row" key={entry.id}><div><b>{entry.action.toUpperCase()} {entry.entity_type}</b><small>{itemName} · {dateTime(entry.created_at)}</small></div><div className="row-actions compact"><button className="iconbtn" title="Download audit snapshot" aria-label="Download audit snapshot" onClick={() => { const url = URL.createObjectURL(new Blob([JSON.stringify(entry.snapshot, null, 2)], { type: 'application/json' })); const anchor = document.createElement('a'); anchor.href = url; anchor.download = `auction-audit-${entry.id}.json`; anchor.click(); URL.revokeObjectURL(url); }}><Download size={15}/></button><button className="iconbtn danger-icon" title="Delete this audit record" aria-label="Delete this audit record" disabled={busy} onClick={() => deleteAuditEntry(entry)}><Trash2 size={15}/></button></div></div>;
          }) : <p className="muted">Team and player deletions will be recorded here.</p>}</section>}
        </>}

        {tab === 'manage' && isHost && <div className="managegrid">
          <section className="panel"><h3><Users size={17}/> Team setup</h3><p className="muted">Create up to {configuredTeamCount} teams. Team changes are managed from Teams & Purse.</p><form onSubmit={addTeam}><label>Team name<input value={newTeam.name} onChange={(event) => setNewTeam({ ...newTeam, name: event.target.value })} required/></label><label>Captain name<input value={newTeam.captain} onChange={(event) => setNewTeam({ ...newTeam, captain: event.target.value })} required/></label><label>Starting purse (₹)<input type="number" min="1" value={newTeam.purse} onChange={(event) => setNewTeam({ ...newTeam, purse: event.target.value })} required/></label><button className="primary" disabled={busy || teams.length >= configuredTeamCount}><Plus size={16}/> Add team ({teams.length}/{configuredTeamCount})</button></form></section>
          <section className="panel"><h3><UserPlus size={17}/> Register player</h3><p className="muted">Register any number up to the configured limit. Auction can start with one player. Player registration is paused during the unsold lottery.</p><form onSubmit={addPlayer}><label>Player name<input value={newPlayer.name} onChange={(event) => setNewPlayer({ ...newPlayer, name: event.target.value })} required/></label><label>Category<input value={newPlayer.category} onChange={(event) => setNewPlayer({ ...newPlayer, category: event.target.value })}/></label><label>Base price (₹)<input type="number" min="0" step="1" value={newPlayer.base} onChange={(event) => setNewPlayer({ ...newPlayer, base: event.target.value })} required/></label><button className="primary" disabled={busy || players.length >= configuredMaxPlayers || auction?.status === 'lottery'}><Plus size={16}/> Register player ({players.length}/{configuredMaxPlayers})</button></form></section>
          <section className="panel full"><h3><Settings size={17}/> Season and auction settings</h3><p className="muted">Change these settings from the website each year. No source-code edit is required for normal annual configuration.</p><form onSubmit={saveAuctionSettings}><div className="settings-grid"><label>Season name<input value={settingsDraft.season_name} onChange={(event) => setSettingsDraft({ ...settingsDraft, season_name: event.target.value })} required/></label><label>Required number of teams<input type="number" min="2" max="30" value={settingsDraft.required_team_count} onChange={(event) => setSettingsDraft({ ...settingsDraft, required_team_count: event.target.value })} required/></label><label>Maximum registered players<input type="number" min="1" max="500" value={settingsDraft.max_players} onChange={(event) => setSettingsDraft({ ...settingsDraft, max_players: event.target.value })} required/></label><label>Squad size per team<input type="number" min="1" max="100" value={settingsDraft.squad_size} onChange={(event) => setSettingsDraft({ ...settingsDraft, squad_size: event.target.value })} required/></label><label>Unsold re-auction rounds before lottery<input type="number" min="2" max="2" value="2" disabled readOnly/></label><label>Default team purse (₹)<input type="number" min="1" value={settingsDraft.default_purse} onChange={(event) => setSettingsDraft({ ...settingsDraft, default_purse: event.target.value })} required/></label><label>Allowed bid increments (comma separated ₹)<input value={settingsDraft.incrementsText} onChange={(event) => setSettingsDraft({ ...settingsDraft, incrementsText: event.target.value })} placeholder="1000, 2000, 5000" required/></label></div><div className="row-actions"><button className="primary" disabled={busy}><Save size={16}/> Save settings</button></div></form></section>
          <section className="panel"><h3><CalendarDays size={17}/> Start a new season</h3><p className="muted">Archives the current season, clears its player list, bids and sales, and retains teams and captain accounts.</p><form onSubmit={startNewSeason}><label>New season name<input value={newSeasonName} onChange={(event) => setNewSeasonName(event.target.value)} required/></label><button className="danger" disabled={busy}><CalendarDays size={16}/> Archive and create new season</button></form></section>
          <section className="panel"><h3><Shield size={17}/> Host controls</h3><p className="muted">The lottery starts automatically after the two unsold re-auction passes. You can also start it early at any time. Starting it during a live lot closes that lot as unsold; its bids remain in history but do not count as a sale. Each lottery draw asks the host to confirm the player's gender. The backend prioritizes teams without a female player, reserves their final squad slot, protects enough female-or-unclassified candidates and sufficient purse for remaining female-or-unclassified candidates during male assignments, and charges the base price only after a safe team is selected.</p><div className="hostactions">{auction?.status !== 'lottery' && <button className="primary" onClick={startAuction} disabled={busy || !canStart || (Boolean(currentPlayer) && auction?.status === 'live') || auction?.status === 'completed'}><Play size={16}/> Start / Resume auction</button>}{canStartLottery && <button className={auction?.status === 'lottery' ? 'primary' : 'secondary'} onClick={startLotteryNow} disabled={busy}><Shuffle size={16}/> {auction?.status === 'lottery' ? 'Resume Lottery' : 'Start Lottery Now'}</button>}{lotteryActive && <button className="danger" onClick={stopUnsoldLottery} disabled={busy}><Pause size={16}/> Stop Lottery</button>}<button className="secondary" onClick={pauseAuction} disabled={busy || auction?.status !== 'live'}><Pause size={16}/> Pause auction</button><button className="secondary" onClick={undoLastSale} disabled={busy}><RotateCcw size={16}/> Undo last sale</button><button className="secondary" onClick={exportCSV}><Download size={16}/> Export results</button><button className="danger" onClick={restartAuction} disabled={busy}><RotateCcw size={16}/> Restart same auction</button></div>{currentPlayer && canStartLottery && <p className="warning-note"><AlertTriangle size={15}/> Starting the lottery now will close this lot as unsold. Its bids remain in history but will not count as a sale.</p>}{auction?.status === 'lottery' && !lotteryActive && hasLotteryPool && <p className="warning-note"><AlertTriangle size={15}/> Lottery is paused. Resume it after reviewing team purse, reserved female slots and remaining players.</p>}{!canStart && !hasLotteryPool && <p className="warning-note"><AlertTriangle size={15}/> To start the regular auction, configure exactly {configuredTeamCount} teams and register at least one player (maximum {configuredMaxPlayers}). Current: {teams.length} teams and {players.length} players.</p>}</section>
        </div>}
        <footer className="site-footer"><span>Developed by Patel's</span><span>© 2027 Patel's Development Team. All rights reserved.</span></footer>
      </main>
    </div>
    {lotteryModalOpen && isHost && lotteryActive && <div className="modal-backdrop">
      <section className="lottery-modal" role="dialog" aria-modal="true" aria-labelledby="lottery-modal-title">
        <div className="paneltop"><span className="eyebrow">SMART LOTTERY · HOST CONFIRMATION</span><span className="pill">TEAM AUTO-SELECT</span></div>
        <h2 id="lottery-modal-title">Select Player Gender</h2>
        <p className="muted">Confirm the gender of this player. The system will calculate eligibility and select the team automatically.</p>
        <label>Player to assign<select value={lotteryPlayerId} onChange={(event) => {
          const nextPlayer = lotteryCandidates.find((item) => item.id === event.target.value);
          setLotteryPlayerId(event.target.value);
          setLotteryGender(nextPlayer?.gender || '');
          setLotteryModalError('');
        }} disabled={lotteryRunning || busy || !lotteryCandidates.length}>
          {lotteryCandidates.map((player) => <option key={player.id} value={player.id}>{player.name} · {money(player.base_price)}{player.gender ? ` · ${player.gender}` : ''}</option>)}
        </select></label>
        {selectedLotteryPlayer && <div className="lottery-player-preview"><span>PLAYER SELECTED</span><b>{selectedLotteryPlayer.name}</b><small>Base price {money(selectedLotteryPlayer.base_price)} · {lotteryCandidates.length} player(s) waiting</small></div>}
        <div className="gender-options" role="group" aria-label="Select player gender">
          <button type="button" className={lotteryGender === 'male' ? 'gender-option selected' : 'gender-option'} onClick={() => { setLotteryGender('male'); setLotteryModalError(''); }} disabled={lotteryRunning || busy}>Male</button>
          <button type="button" className={lotteryGender === 'female' ? 'gender-option selected' : 'gender-option'} onClick={() => { setLotteryGender('female'); setLotteryModalError(''); }} disabled={lotteryRunning || busy}>Female</button>
        </div>
        {lotteryModalError && <p className="lottery-error"><AlertTriangle size={15}/>{lotteryModalError}</p>}
        <div className="row-actions lottery-modal-actions">
          <button type="button" className="secondary" onClick={stopUnsoldLottery} disabled={lotteryRunning || busy}><Pause size={15}/> Pause lottery</button>
          <button type="button" className="primary" onClick={confirmLotteryAssignment} disabled={!lotteryPlayerId || !lotteryGender || lotteryRunning || busy}>
            {lotteryRunning ? <><Loader2 size={16} className="spin"/> Assigning…</> : <><Shuffle size={16}/> Confirm & Assign</>}
          </button>
        </div>
      </section>
    </div>}
    {notice && <div className="toast" role="status">{notice}</div>}
  </div>;
}

createRoot(document.getElementById('root')).render(<App/>);
