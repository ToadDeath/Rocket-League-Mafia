// Rocket League Mafia - Supabase lobby connection
// The publishable key is designed for browser use. Never put a service-role key here.
const SUPABASE_URL = "https://ugfdvadraznjbhgycuez.supabase.co";
const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_jWHZ2LnWAX6x74G5vaQbDA_BA56asBB";
const db = window.supabase.createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY);

const $ = (id) => document.getElementById(id);
const screens = [...document.querySelectorAll(".screen")];
let currentRoomCode = null;
let isLobbyCreator = false;
let taskLibraryLoadedFor = null;
let taskLoadInFlightFor = null;
let taskSelectionEditing = false;
let taskPanelExpanded = false;
let refreshTimer = null;
let lobbyRefreshInFlight = false;
let busy = false;
let currentRoundId = null;
let assignmentLoadedFor = null;

const warmedRankIcons = new Set();
function warmRankIcons() {
  rankOrder.forEach((rank) => {
    const src = rankIconPath(rank);
    if (warmedRankIcons.has(src)) return;
    warmedRankIcons.add(src);
    const image = new Image();
    image.decoding = "async";
    image.fetchPriority = "low";
    image.src = src;
  });
}
function show(id) {
  screens.forEach((screen) => screen.classList.toggle("active", screen.id === id));
  if (id === "createScreen" || id === "joinScreen") warmRankIcons();
  window.scrollTo(0, 0);
}
function toast(message) {
  $("toast").textContent = message;
  $("toast").classList.add("show");
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => $("toast").classList.remove("show"), 3200);
}
function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[c]));
}
function setBusy(value, buttonId) {
  busy = value;
  if (buttonId) {
    const button = $(buttonId);
    button.disabled = value;
    button.dataset.originalText ||= button.textContent;
    button.textContent = value ? "Connecting..." : button.dataset.originalText;
  }
}
async function ensureSignedIn() {
  const { data, error } = await db.auth.getSession();
  if (error) throw error;
  if (data.session) return data.session;
  const result = await db.auth.signInAnonymously();
  if (result.error) throw result.error;
  return result.data.session;
}
const rankOrder = ["Unranked","Bronze I","Bronze II","Bronze III","Silver I","Silver II","Silver III","Gold I","Gold II","Gold III","Platinum I","Platinum II","Platinum III","Diamond I","Diamond II","Diamond III","Champion I","Champion II","Champion III","Grand Champion I","Grand Champion II","Grand Champion III","Supersonic Legend"];
function rankIconPath(rank) { return "assets/ranks/" + encodeURIComponent(rank || "Unranked") + ".png"; }
function taskRankLabel(score) { return taskRankGroup(score).label; }
const majorRankGroups = [
  { label: "All ranks", min: 0, rank: null },
  { label: "Bronze", min: 1, rank: "Bronze III" },
  { label: "Silver", min: 4, rank: "Silver III" },
  { label: "Gold", min: 7, rank: "Gold III" },
  { label: "Platinum", min: 10, rank: "Platinum III" },
  { label: "Diamond", min: 13, rank: "Diamond III" },
  { label: "Champion", min: 16, rank: "Champion III" },
  { label: "Grand Champion", min: 19, rank: "Grand Champion III" },
  { label: "Supersonic Legend", min: 22, rank: "Supersonic Legend" }
];
function taskRankGroup(score) {
  const value = Number(score) || 0;
  return [...majorRankGroups].reverse().find(group => group.min > 0 && value >= group.min)
    || majorRankGroups[0];
}
function renderTaskRankGroups(items, editable, role, sharedPool) {
  return majorRankGroups.map(group => {
    const tasks = items.filter(task => taskRankGroup(task.min_rank_score).label === group.label);
    if (!tasks.length) return "";
    const heading = group.rank
      ? '<img class="task-rank-heading-icon" src="' + rankIconPath(group.rank) + '" alt="' +
        escapeHtml(group.rank) + ' rank icon">'
      : "";
    return '<section class="task-rank-group"><h4 class="task-rank-heading">' + heading +
      '<span>' + escapeHtml(group.label) + '</span></h4><div class="task-rank-items">' +
      tasks.map(task => {
        const teammatePoints = Number(task.teammate_difficulty_points ?? task.difficulty_points ?? 3);
        const imposterPoints = Number(task.imposter_difficulty_points ?? task.difficulty_points ?? 3);
        const pointsLabel = sharedPool
          ? 'Teammate: ' + teammatePoints + ' pts · Imposter: ' + imposterPoints + ' pts'
          : Number(role === "teammate" ? teammatePoints : imposterPoints) + ' pts';
        return editable
          ? '<label class="task-option"><input type="checkbox" data-task-id="' + escapeHtml(task.id) +
            '"' + (task.selected ? " checked" : "") + '><span class="task-option-copy"><span class="task-name">' +
            escapeHtml(task.task_text) + '</span><small class="task-meta">' + pointsLabel + '</small></span></label>'
          : '<div class="task-option task-option-readonly' + (task.selected ? ' is-selected' : '') +
            '"><span class="task-option-copy"><span class="task-name">' + escapeHtml(task.task_text) +
            '</span><small class="task-meta">' + pointsLabel + '</small></span><small>' +
            (task.selected ? 'IN ROTATION' : 'AVAILABLE') + '</small></div>';
      }).join("") + '</div></section>';
  }).join("") || '<p class="muted tiny">No tasks available.</p>';
}

function updateRankPreview(selectId, imageId) {
  const rank = $(selectId).value;
  const prefix = selectId === "hostRank" ? "host" : "join";
  const image = $(imageId);
  const value = $(prefix + "RankValue");
  const trigger = $(prefix + "RankTrigger");
  image.alt = "";
  image.hidden = !rank;
  image.onerror = () => { image.hidden = true; };
  image.onload = () => { image.hidden = false; };
  if (rank) {
    image.src = rankIconPath(rank);
    value.textContent = rank;
  } else {
    image.onerror = null;
    image.onload = null;
    image.removeAttribute("src");
    value.textContent = "Select your rank";
  }
  trigger.classList.toggle("has-rank", !!rank);
  const panel = $(prefix + "RankOptions");
  panel.querySelectorAll("[data-rank]").forEach((option) => {
    const selected = option.dataset.rank === rank;
    option.classList.toggle("is-selected", selected);
    option.setAttribute("aria-pressed", String(selected));
  });
}

const rankPickerGroups = [
  { label: "Unranked", ranks: ["Unranked"] },
  { label: "Bronze", ranks: ["Bronze I", "Bronze II", "Bronze III"] },
  { label: "Silver", ranks: ["Silver I", "Silver II", "Silver III"] },
  { label: "Gold", ranks: ["Gold I", "Gold II", "Gold III"] },
  { label: "Platinum", ranks: ["Platinum I", "Platinum II", "Platinum III"] },
  { label: "Diamond", ranks: ["Diamond I", "Diamond II", "Diamond III"] },
  { label: "Champion", ranks: ["Champion I", "Champion II", "Champion III"] },
  { label: "Grand Champion", ranks: ["Grand Champion I", "Grand Champion II", "Grand Champion III"] },
  { label: "Supersonic Legend", ranks: ["Supersonic Legend"] }
];

function closeRankPickers(exceptId = null) {
  document.querySelectorAll(".rank-picker.is-open").forEach((picker) => {
    if (picker.id === exceptId) return;
    picker.classList.remove("is-open");
    const trigger = picker.querySelector(".rank-picker-trigger");
    const panel = picker.querySelector(".rank-picker-panel");
    trigger.setAttribute("aria-expanded", "false");
    panel.hidden = true;
  });
}

function renderRankPicker(selectId) {
  const prefix = selectId === "hostRank" ? "host" : "join";
  const picker = $(prefix + "RankPicker");
  const select = $(selectId);
  const trigger = $(prefix + "RankTrigger");
  const panel = $(prefix + "RankOptions");

  rankPickerGroups.forEach((group) => {
    const section = document.createElement("section");
    section.className = "rank-picker-group";
    const grid = document.createElement("div");
    grid.className = "rank-picker-grid" + (group.ranks.length === 1 ? " rank-picker-grid-single" : "");
    group.ranks.forEach((rank) => {
      const option = document.createElement("button");
      option.type = "button";
      option.className = "rank-picker-option";
      option.dataset.rank = rank;
      option.setAttribute("aria-label", rank);
      option.setAttribute("aria-pressed", "false");

      const image = document.createElement("img");
      image.src = rankIconPath(rank);
      image.alt = "";
      image.loading = "eager";
      image.decoding = "async";

      const label = document.createElement("span");
      label.textContent = rank;
      option.append(image, label);
      option.addEventListener("click", () => {
        select.value = rank;
        select.dispatchEvent(new Event("change", { bubbles: true }));
        closeRankPickers();
        trigger.focus();
      });
      grid.appendChild(option);
    });
    section.appendChild(grid);
    panel.appendChild(section);
  });

  trigger.addEventListener("click", () => {
    const opening = panel.hidden;
    closeRankPickers(picker.id);
    picker.classList.toggle("is-open", opening);
    panel.hidden = !opening;
    trigger.setAttribute("aria-expanded", String(opening));
  });
  select.addEventListener("change", () => updateRankPreview(selectId, prefix + "RankIcon"));
  updateRankPreview(selectId, prefix + "RankIcon");
}

["hostRank","joinRank"].forEach(renderRankPicker);

document.addEventListener("click", (event) => {
  if (!event.target.closest(".rank-picker")) closeRankPickers();
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") closeRankPickers();
});
async function saveMyRank(rank) {
  const { error } = await db.rpc("set_player_rank", { p_room_code: currentRoomCode, p_rank: rank });
  if (error) throw error;
}
function renderTeamColumns(players, targetId, panelId, cardMode = false) {
  const teams = [1, 2].map(teamNo => players.filter(player => Number(player.team_number) === teamNo));
  const hasTeams = teams.some(team => team.length);
  const target = $(targetId);
  const panel = panelId ? $(panelId) : null;
  if (panel) panel.hidden = !hasTeams;
  if (!hasTeams) {
    target.innerHTML = "";
    return false;
  }
  const names = ["BLUE", "ORANGE"];
  const classes = ["blue-team", "orange-team"];
  target.innerHTML = teams.map((team, index) =>
    '<section class="team-roster-column ' + classes[index] + '">' +
      '<div class="team-roster-heading">' + names[index] + ' TEAM</div>' +
      team.map(player => cardMode
        ? '<div class="team-roster-player' + (player.is_me ? ' is-me' : '') + '"><span class="team-roster-name">' +
          escapeHtml(player.display_name) + '</span><img class="team-roster-rank-icon" src="' + rankIconPath(player.rank) + '" alt="' +
          escapeHtml(player.rank || "Unranked") + '"></div>'
        : '<div class="team-roster-player' + (player.is_me ? ' is-me' : '') + '"><span class="team-roster-name">' +
          escapeHtml(player.display_name) + '</span><img class="team-roster-rank-icon" src="' + rankIconPath(player.rank) + '" alt="' +
          escapeHtml(player.rank || "Unranked") + '"></div>'
      ).join("") +
    '</section>'
  ).join("");
  return true;
}

function renderRankedLobby(rankData) {
  const players = rankData.players || [];
  $("playerPanelTitle").textContent = "PLAYERS";
  $("playerList").classList.remove("team-roster-columns");
  $("playerList").innerHTML = players.map(player =>
    '<div class="player' + (player.is_me ? ' is-me' : '') + '"><img class="rank-icon" src="' + rankIconPath(player.rank) + '" alt="' +
    escapeHtml(player.rank || "Unranked") + '"><div class="player-name">' + escapeHtml(player.display_name) + '</div></div>'
  ).join("");
}
function readSettings() {
  return {
    imposter_count: Number($("imposterCount").value),
    teammate_task_points: Number($("teammateTaskPts").value),
    teammate_win_points: Number($("teammateWinPts").value),
    correct_vote_points: Number($("correctVotePts").value),
    imposter_loss_points: Number($("imposterLossPts").value),
    imposter_task_points: Number($("imposterTaskPts").value),
    imposter_majority_alignment_bonus: Number($("imposterVotePts").value)
  };
}
function startLobbyRefresh() {
  stopLobbyRefresh();
  refreshLobby();
  refreshTimer = setInterval(refreshLobby, 1500);
}
function stopLobbyRefresh() {
  if (refreshTimer) clearInterval(refreshTimer);
  refreshTimer = null;
}
async function refreshLobby() {
  if (!currentRoomCode || lobbyRefreshInFlight) return;
  lobbyRefreshInFlight = true;
  try {
  const { data, error } = await db.rpc("get_room_state", { p_room_code: currentRoomCode });
  if (error) {
    console.error(error);
    toast("Couldn't refresh the lobby: " + error.message);
    return;
  }
  $("roomCode").textContent = data.room_code;
  const players = data.players || [];
  const { data: rankedData, error: rankedError } = await db.rpc("get_lobby_players", { p_room_code: currentRoomCode });
  if (rankedError) { console.error(rankedError); toast("Couldn't load player ranks: " + rankedError.message); }
  else renderRankedLobby(rankedData);
  isLobbyCreator = !!data.is_creator;
  if (data.room_status === "finished") { await showFinalStandings(); return; }
  $("endGameBtn").hidden = !isLobbyCreator;
  $("startGameBtn").hidden = !isLobbyCreator;
  $("newRoundBtn").hidden = !isLobbyCreator;
  $("toggleTaskPanelBtn").hidden = data.room_status !== "waiting";
  $("taskSelectionPanel").hidden = data.room_status !== "waiting" || !taskPanelExpanded;
  if (data.room_status !== "waiting") {
    taskSelectionEditing = false;
    taskPanelExpanded = false;
  } else if (!taskSelectionEditing && taskPanelExpanded) {
    // Refresh the shared task rotation while players have it open.
    await loadLobbyTasks(true);
  }
  updateTaskSelectionMode();

  if (data.current_round) currentRoundId = data.current_round.id;

  // Load this player's private assignment once, then follow the shared round status.
  if (data.current_round?.status === "playing" && data.current_round.id !== assignmentLoadedFor) {
    try {
      const { data: assignment, error: assignmentError } = await db.rpc("get_my_assignment", {
        p_round_id: data.current_round.id
      });
      if (assignmentError) throw assignmentError;
      $("roundNumber").textContent = String(data.current_round.round_number).padStart(2, "0");
      const myRank = rankedData?.players?.find(player => player.id === data.my_player_id)?.rank || "Unranked";
      $("rolePlayerRankIcon").src = rankIconPath(myRank);
      $("rolePlayerRankIcon").alt = myRank + " rank";
      $("reportPlayerRankIcon").src = rankIconPath(myRank);
      $("reportPlayerRankIcon").alt = myRank + " rank";
      $("rolePlayerName").textContent = assignment.player_name || "";
      if (rankedData?.players) {
        renderTeamColumns(rankedData.players, "roundTeamRoster", "roundTeamPanel", true);
        renderTeamColumns(rankedData.players, "howDidItGoTeams", "howDidItGoTeamsPanel", true);
      }
      $("roleTitle").textContent = assignment.role === "imposter" ? "IMPOSTER" : "TEAMMATE";
      $("roleSymbol").textContent = assignment.role === "imposter" ? "◆" : "◇";
      $("roleCard").classList.toggle("imposter", assignment.role === "imposter");
      $("roleCard").dataset.role = assignment.role;
      $("roleTaskTitle").innerHTML = '<span class="assigned-task-name">' + escapeHtml(assignment.task) +
        '</span><small class="assigned-task-points">' + Number(assignment.task_points || 3) + ' pts</small>';
      $("reportPlayerName").textContent = assignment.player_name || "";
      $("reportRoleLabel").textContent = assignment.role === "imposter" ? "IMPOSTER" : "TEAMMATE";
      $("reportTaskTitle").textContent = assignment.task;
      $("reportSecretCard").classList.toggle("imposter", assignment.role === "imposter");
      $("resultsScreen").classList.toggle("imposter-report", assignment.role === "imposter");
      assignmentLoadedFor = data.current_round.id;
      show("roleScreen");
      toast("Round started. Your role is ready.");
    } catch (assignmentError) {
      console.error(assignmentError);
      toast("Your assignment couldn't load: " + assignmentError.message);
    }
  }

  if (data.current_round?.status === "playing" || data.current_round?.status === "voting" || data.current_round?.status === "completed") {
    await updateRoundProgress(players, data.current_round.status, data.my_player_id);
  }
  $("playerCount").textContent = players.length + (players.length === 1 ? " PLAYER" : " PLAYERS");
  } finally {
    lobbyRefreshInFlight = false;
  }
}

async function loadLobbyTasks(force = false) {
  if (!currentRoomCode || (!force && taskLibraryLoadedFor === currentRoomCode) ||
      taskLoadInFlightFor === currentRoomCode) return;
  const roomCode = currentRoomCode;
  taskLoadInFlightFor = roomCode;
  try {
  const { data, error } = await db.rpc("get_lobby_tasks", { p_room_code: roomCode });
  if (error) {
    console.error(error);
    toast("Couldn't load the task list: " + error.message);
    return;
  }
  if (currentRoomCode !== roomCode) return;
  const tasks = data.tasks || [];
  const sharedPool = !!data.shared_task_pool;
  const sharedToggle = $("sharedTaskPoolToggle");
  sharedToggle.checked = sharedPool;
  sharedToggle.disabled = !isLobbyCreator || taskSelectionEditing;
  const renderTasks = (role, targetId) => {
    const items = tasks.filter(task => task.role === role);
    $(targetId).innerHTML = renderTaskRankGroups(items, taskSelectionEditing && isLobbyCreator, role, sharedPool);
  };
  renderTasks("teammate", "teammateTaskList");
  renderTasks("imposter", "imposterTaskList");
  const selectedTeammate = tasks.filter(task => task.role === "teammate" && task.selected).length;
  const selectedImposter = tasks.filter(task => task.role === "imposter" && task.selected).length;
  $("taskSelectionCounts").textContent = sharedPool
    ? (selectedTeammate + selectedImposter) + " selected tasks available to both roles"
    : selectedTeammate + " teammate tasks · " + selectedImposter + " imposter tasks selected";
  taskLibraryLoadedFor = roomCode;
  } finally {
    if (taskLoadInFlightFor === roomCode) taskLoadInFlightFor = null;
  }
}
function updateTaskSelectionMode() {
  $("editTaskSelectionBtn").hidden = !isLobbyCreator || taskSelectionEditing;
  $("saveTaskSelectionBtn").hidden = !taskSelectionEditing;
  $("cancelTaskSelectionBtn").hidden = !taskSelectionEditing;
  $("taskSelectionPanel").classList.toggle("is-editing", taskSelectionEditing);
}
$("toggleTaskPanelBtn").onclick = async () => {
  if (!isLobbyCreator && taskSelectionEditing) return;
  taskPanelExpanded = !taskPanelExpanded;
  $("taskSelectionPanel").hidden = !taskPanelExpanded;
  $("toggleTaskPanelBtn").textContent = taskPanelExpanded ? "Hide task rotation" : "View task rotation";
  $("toggleTaskPanelBtn").setAttribute("aria-expanded", String(taskPanelExpanded));
  if (taskPanelExpanded) await loadLobbyTasks(true);
};
$("editTaskSelectionBtn").onclick = async () => {
  if (!isLobbyCreator) return;
  taskSelectionEditing = true;
  taskLibraryLoadedFor = null;
  await loadLobbyTasks();
  updateTaskSelectionMode();
};
$("cancelTaskSelectionBtn").onclick = async () => {
  taskSelectionEditing = false;
  taskLibraryLoadedFor = null;
  await loadLobbyTasks();
  updateTaskSelectionMode();
};
$("sharedTaskPoolToggle").addEventListener("change", async () => {
  if (!currentRoomCode || !isLobbyCreator || taskSelectionEditing) return;
  const toggle = $("sharedTaskPoolToggle");
  const requestedValue = toggle.checked;
  toggle.disabled = true;
  try {
    const { error } = await db.rpc("save_shared_task_pool", {
      p_room_code: currentRoomCode,
      p_enabled: requestedValue
    });
    if (error) throw error;
    taskLibraryLoadedFor = null;
    await loadLobbyTasks(true);
    toast(requestedValue
      ? "Both roles can now receive any selected task."
      : "Task pools are separated by role again.");
  } catch (error) {
    toggle.checked = !requestedValue;
    toast(error.message || "Couldn't update the shared task pool");
  } finally {
    toggle.disabled = !isLobbyCreator || taskSelectionEditing;
  }
});

$("saveTaskSelectionBtn").onclick = async () => {
  if (!currentRoomCode || !isLobbyCreator || !taskSelectionEditing || busy) return;
  const selectedIds = [...document.querySelectorAll("#taskSelectionPanel input[data-task-id]:checked")]
    .map(input => input.dataset.taskId);
  const button = $("saveTaskSelectionBtn");
  button.disabled = true;
  const originalText = button.textContent;
  button.textContent = "Saving...";
  try {
    const { error } = await db.rpc("save_task_selection", {
      p_room_code: currentRoomCode,
      p_task_ids: selectedIds
    });
    if (error) throw error;
    taskSelectionEditing = false;
    taskLibraryLoadedFor = null;
    await loadLobbyTasks();
    updateTaskSelectionMode();
    toast("Task selection saved.");
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't save task selection");
  } finally {
    button.disabled = false;
    button.textContent = originalText;
  }
};

async function createLobby() {
  const name = $("hostName").value.trim();
  const rank = $("hostRank").value;
  if (!name) return toast("Enter your player name");
  if (!rank) return toast("Select your Rocket League rank");
  setBusy(true, "makeLobbyBtn");
  try {
    await ensureSignedIn();
    const { data, error } = await db.rpc("create_room", {
      p_display_name: name,
      p_settings: readSettings()
    });
    if (error) throw error;
    currentRoomCode = data.room_code;
    await saveMyRank(rank);
    taskLibraryLoadedFor = null;
    taskPanelExpanded = false;
    $("toggleTaskPanelBtn").textContent = "View task rotation";
    $("toggleTaskPanelBtn").setAttribute("aria-expanded", "false");
    $("toggleTaskPanelBtn").hidden = false;
    $("taskSelectionPanel").hidden = true;
    $("roomCode").textContent = currentRoomCode;
    show("lobbyScreen");
    loadLobbyTasks();
    startLobbyRefresh();
    toast("Lobby created. Share the room code with your players.");
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't create the lobby");
  } finally {
    setBusy(false, "makeLobbyBtn");
  }
}
async function joinLobby() {
  const name = $("joinName").value.trim();
  const code = $("roomCodeInput").value.trim().toUpperCase();
  const rank = $("joinRank").value;
  if (!name || !code) return toast("Enter your player name and room code");
  if (!rank) return toast("Select your Rocket League rank");
  setBusy(true, "demoJoinBtn");
  try {
    await ensureSignedIn();
    const { data, error } = await db.rpc("join_room", {
      p_room_code: code,
      p_display_name: name
    });
    if (error) throw error;
    currentRoomCode = data.room_code;
    await saveMyRank(rank);
    taskLibraryLoadedFor = null;
    taskPanelExpanded = false;
    $("toggleTaskPanelBtn").textContent = "View task rotation";
    $("toggleTaskPanelBtn").setAttribute("aria-expanded", "false");
    $("toggleTaskPanelBtn").hidden = false;
    $("taskSelectionPanel").hidden = true;
    $("roomCode").textContent = currentRoomCode;
    show("lobbyScreen");
    loadLobbyTasks();
    startLobbyRefresh();
    toast("You joined the lobby.");
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't join the lobby");
  } finally {
    setBusy(false, "demoJoinBtn");
  }
}

document.querySelectorAll("[data-back]").forEach((button) => {
  button.addEventListener("click", () => show(button.dataset.back));
});
$("createBtn").onclick = () => show("createScreen");
$("joinBtn").onclick = () => show("joinScreen");
$("homeLink").onclick = (event) => { event.preventDefault(); stopLobbyRefresh(); currentRoomCode = null; taskLibraryLoadedFor = null; show("homeScreen"); };
$("helpBtn").onclick = () => $("helpDialog").showModal();
$("closeHelp").onclick = $("closeHelp2").onclick = () => $("helpDialog").close();
$("makeLobbyBtn").onclick = createLobby;
$("demoJoinBtn").onclick = joinLobby;
["joinName", "roomCodeInput"].forEach(id => $(id).addEventListener("keydown", event => {
  if (event.key === "Enter") { event.preventDefault(); joinLobby(); }
}));
$("copyCode").onclick = async () => {
  try {
    await navigator.clipboard.writeText($("roomCode").textContent);
    toast("Room code copied.");
  } catch {
    toast("Room code: " + $("roomCode").textContent);
  }
};
$("leaveLobbyBtn").onclick = async () => {
  if (!currentRoomCode) { show("homeScreen"); return; }
  const code = currentRoomCode;
  $("leaveLobbyBtn").disabled = true;
  try {
    const { error } = await db.rpc("leave_room", { p_room_code: code });
    if (error) throw error;
    stopLobbyRefresh();
    currentRoomCode = null;
    taskLibraryLoadedFor = null;
    show("homeScreen");
    toast("You left the lobby.");
  } catch (error) {
    toast(error.message || "Couldn't leave the lobby");
  } finally {
    $("leaveLobbyBtn").disabled = false;
  }
};
$("startGameBtn").onclick = async () => {
  if (!currentRoomCode || busy) return;
  setBusy(true, "startGameBtn");
  try {
    const { data, error } = await db.rpc("start_round", { p_room_code: currentRoomCode });
    if (error) throw error;
    toast("Round " + data.round_number + " started for " + data.players_in_round + " active players.");
    // Poll immediately so the player who launched also receives their private assignment.
    await refreshLobby();
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't start the round");
  } finally {
    setBusy(false, "startGameBtn");
  }
};

let selectedMatchResult = null;
let selectedTaskCompleted = null;
let selectedVoteTarget = null;
let progressBusy = false;
let finalizingRound = false;
let resultsShownFor = null;

async function updateRoundProgress(players, knownStatus, myPlayerId) {
  if (!currentRoundId || progressBusy) return;
  progressBusy = true;
  try {
    const { data: progress, error } = await db.rpc("get_round_progress", {
      p_round_id: currentRoundId
    });
    if (error) throw error;

    if (progress.status === "playing") {
      if (progress.my_report_submitted && $("resultsScreen").classList.contains("active")) {
        $("submitResultsBtn").textContent = "Submitted";
    $("submitResultsBtn").classList.add("submitted");
        $("submitResultsBtn").disabled = true;
        $("resultsWaitMessage").textContent =
          "Your report is saved. Waiting for the other players (" +
          progress.reports_received + "/" + progress.reports_total + ").";
      }
      return;
    }

    if (progress.status === "voting") {
      if (!$("voteScreen").classList.contains("active") &&
          !$("voteResultsScreen").classList.contains("active") &&
          !$("scoreboardScreen").classList.contains("active")) {
        show("voteScreen");
      }
      $("voteProgress").textContent = progress.votes_received + "/" + progress.votes_total;
      $("submitVoteBtn").disabled = progress.my_vote_submitted || !selectedVoteTarget;
      $("submitVoteBtn").textContent = progress.my_vote_submitted ? "Vote submitted" : "Submit vote";
      $("submitVoteBtn").classList.toggle("submitted", progress.my_vote_submitted);
      if (!progress.my_vote_submitted) renderVoteChoices(players, myPlayerId);
      if (progress.votes_total > 0 && progress.votes_received >= progress.votes_total) {
        await finishRoundAndShowResults();
      }
      return;
    }

    if (progress.status === "completed") {
      await showRoundResults();
    }
  } catch (error) {
    console.error("Round progress:", error);
  } finally {
    progressBusy = false;
  }
}

function renderVoteChoices(players, myPlayerId) {
  const list = $("voteList");
  if (!list || list.dataset.rendered === currentRoundId) return;
  list.innerHTML = players.filter(player => player.id !== myPlayerId).map(player =>
    '<button class="choice vote-choice" type="button" data-vote-target="' +
    escapeHtml(player.id) + '">' + escapeHtml(player.display_name) + '</button>'
  ).join("");
  list.dataset.rendered = currentRoundId;
  list.querySelectorAll("[data-vote-target]").forEach(button => {
    button.addEventListener("click", () => {
      selectedVoteTarget = button.dataset.voteTarget;
      list.querySelectorAll("[data-vote-target]").forEach(item =>
        item.classList.toggle("selected", item === button)
      );
      $("submitVoteBtn").disabled = false;
    });
  });
}

async function finishRoundAndShowResults() {
  if (finalizingRound || !currentRoundId) return;
  finalizingRound = true;
  try {
    const { error } = await db.rpc("finalize_round", { p_round_id: currentRoundId });
    if (error && !/already been finalized/i.test(error.message)) {
      // Another player's browser may have finalized it first. Confirm below.
      const { data: state } = await db.rpc("get_round_progress", { p_round_id: currentRoundId });
      if (state?.status !== "completed") throw error;
    }
    await showRoundResults();
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't finalize the round");
  } finally {
    finalizingRound = false;
  }
}

async function showRoundResults() {
  if (!currentRoundId) return;
  if (resultsShownFor === currentRoundId) return;
  const roundId = currentRoundId;
  const { data, error } = await db.rpc("get_round_results", { p_round_id: roundId });
  if (error) {
    console.error(error);
    toast("Couldn't load round results: " + error.message);
    return;
  }
  if (currentRoundId !== roundId) return;

  const imposters = data.imposters || [];
  const names = imposters.map(player => player.display_name).join(", ");
  const isImposter = data.my_role === "imposter";
  const success = isImposter ? !data.correct_vote : data.correct_vote;
  const outcomeCard = $("roundOutcomeCard");
  outcomeCard.classList.remove("success", "failure", "neutral");
  outcomeCard.classList.add(success ? "success" : "failure");

  $("voteOutcomeTitle").textContent = isImposter
    ? (success ? "You fooled the group." : "You were caught.")
    : (success ? "The imposter was caught." : "The imposter got away.");
  $("roundOutcomeStatus").textContent = success ? "SUCCESS" : "ROUND FAILED";
  $("roundOutcomeRole").textContent = isImposter ? "IMPOSTER RESULT" : "TEAMMATE RESULT";

  if (isImposter) {
    if (data.correct_vote) {
      $("voteSummary").textContent = "The group identified you as the imposter.";
    } else if (data.tie) {
      $("voteSummary").textContent = "The vote was tied. No player was identified.";
    } else {
      $("voteSummary").textContent = "The group voted for " +
        (data.identified_player || "another player") + ". You avoided being identified.";
    }
  } else if (data.correct_vote) {
    $("voteSummary").textContent = "The group identified " +
      (data.identified_player || "the imposter") + " as the imposter.";
  } else if (data.tie) {
    $("voteSummary").textContent = "The vote was tied. No player was identified.";
  } else {
    const votedForMe = (data.leaderboard || []).some(player =>
      player.is_you && player.player_id === data.identified_player_id
    );
    $("voteSummary").textContent = votedForMe
      ? "The group voted for you. The imposter was not identified."
      : "The group voted for " + (data.identified_player || "another player") +
        ". The imposter was not identified.";
  }

  let roundTeamPlayers = [];
  try {
    const { data: rankedData, error: rankedError } = await db.rpc("get_round_teams", {
      p_round_id: roundId
    });
    if (rankedError) throw rankedError;
    roundTeamPlayers = rankedData.players || [];
  } catch (teamError) {
    console.error("Couldn't load round teams:", teamError);
  }
  renderTeamColumns(roundTeamPlayers, "howDidItGoTeams", "howDidItGoTeamsPanel", true);

  const signedPoints = value => (Number(value) > 0 ? "+" : "") + Number(value || 0) + " pts";
  const matchResult = data.my_match_result === "win" ? "Won" : "Lost";
  const taskResult = data.my_task_completed ? "Completed" : "Not completed";
  let voteLabel = "No vote bonus";
  if (isImposter && data.correct_vote) voteLabel = "Caught";
  else if (isImposter && Number(data.vote_points || 0) > 0) voteLabel = "Voted with the majority";
  else if (isImposter && data.tie) voteLabel = "Vote tied";
  else if (isImposter) voteLabel = "Avoided detection";
  else if (Number(data.vote_points || 0) > 0) voteLabel = "Correctly identified the imposter";
  else if (data.tie) voteLabel = "Vote tied";
  else voteLabel = "Incorrect vote";

  const pointRows = [
    ["Match result", matchResult, data.match_points],
    ["Secret task", taskResult, data.task_points],
    ["Vote", voteLabel, data.vote_points]
  ];
  $("pointsBreakdown").innerHTML = '<div class="points-breakdown-heading"><strong>YOUR POINTS THIS ROUND</strong></div>' +
    '<div class="points-breakdown-grid">' +
    pointRows.map(([label, status, points]) =>
      '<div class="points-breakdown-row"><div><strong>' + label + '</strong><small>' + status + '</small></div>' +
      '<b class="' + (Number(points) > 0 ? 'points-up' : Number(points) < 0 ? 'points-down' : 'points-zero') + '">' +
      signedPoints(points) + '</b></div>'
    ).join("") + '</div>';

  $("scoreboardList").innerHTML = (data.leaderboard || []).map((player, index) => {
    const showMovement = Number(data.round_number) > 1;
    const movement = Number(player.rank_change || 0);
    const movementText = movement > 0 ? "↑ " + movement : movement < 0 ? "↓ " + Math.abs(movement) : "—";
    const movementClass = movement > 0 ? "rank-up" : movement < 0 ? "rank-down" : "rank-stay";
    return '<div class="scoreboard-row' + (player.is_you ? ' is-you' : '') + '">' +
      '<div class="rank-number rank-' + (index === 0 ? 'first' : index === 1 ? 'second' : index === 2 ? 'third' : 'other') + '">' + (index + 1) + '</div>' +
      '<div class="scoreboard-player"><strong>' + escapeHtml(player.display_name) +
      (player.is_you ? ' <span class="you-tag">YOU</span>' : '') + '</strong>' +
      (showMovement ? '<small class="' + movementClass + '">' + movementText + ' places</small>' : '') + '</div>' +
      '<div class="score-total"><strong class="leaderboard-score">' + player.score + '<small>PTS</small></strong>' +
      '<small class="round-points ' + (Number(player.round_points) > 0 ? 'points-up' : Number(player.round_points) < 0 ? 'points-down' : 'points-zero') +
      '">' + (Number(player.round_points) > 0 ? '+' : '') + Number(player.round_points || 0) + ' this round</small></div></div>';
  }).join("");
  const teamByPlayerId = new Map(roundTeamPlayers.map(player => [player.id, player]));
  const cards = data.cards || [];
  const teamGroups = [1, 2].map(teamNo => ({
    teamNo,
    cards: cards.filter(card => Number(teamByPlayerId.get(card.player_id)?.team_number) === teamNo)
  }));
  $("revealedCards").innerHTML = teamGroups.map((group, index) =>
    '<section class="revealed-team-column ' + (index === 0 ? "blue-team" : "orange-team") + '">' +
      '<div class="revealed-team-heading">' + (index === 0 ? "BLUE" : "ORANGE") + ' TEAM</div>' +
      '<div class="revealed-team-cards">' + group.cards.map(card => {
        const teamPlayer = teamByPlayerId.get(card.player_id);
        const rank = teamPlayer?.rank || "Unranked";
        const isMe = (data.leaderboard || []).some(player => player.is_you && player.player_id === card.player_id);
        return '<div class="revealed-role-card ' + (card.role === "imposter" ? "imposter" : "teammate") + (isMe ? " is-you" : "") + '">' +
          '<img class="revealed-rank-icon card-rank-corner" src="' + rankIconPath(rank) + '" alt="' +
          escapeHtml(rank) + ' rank">' +
          '<div class="revealed-player-name">' + escapeHtml(card.display_name) + '</div>' +
          '<div class="revealed-role">' + (card.role === "imposter" ? "IMPOSTER" : "TEAMMATE") +
          '</div><div class="revealed-task">' + escapeHtml(card.task_text) + '</div></div>';
      }).join("") + '</div></section>'
  ).join("");
  resultsShownFor = roundId;
  show("voteResultsScreen");
}

$("goResultsBtn").onclick = () => {
  if (!currentRoundId) return toast("I couldn't find the active round. Refresh the lobby and try again.");
  $("resultsRound").textContent = $("roundNumber").textContent;
  selectedMatchResult = null;
  selectedTaskCompleted = null;
  document.querySelectorAll("[data-result], [data-task]").forEach((button) => button.classList.remove("selected"));
  $("submitResultsBtn").disabled = true;
  $("submitResultsBtn").textContent = "Submit";
  $("submitResultsBtn").classList.remove("submitted");
  $("resultsWaitMessage").textContent = "";
  show("resultsScreen");
};

document.querySelectorAll("[data-result]").forEach((button) => {
  button.onclick = () => {
    selectedMatchResult = button.dataset.result;
    document.querySelectorAll("[data-result]").forEach((choice) => choice.classList.toggle("selected", choice === button));
    $("submitResultsBtn").disabled = selectedMatchResult === null || selectedTaskCompleted === null;
  };
});
document.querySelectorAll("[data-task]").forEach((button) => {
  button.onclick = () => {
    selectedTaskCompleted = button.dataset.task === "yes";
    document.querySelectorAll("[data-task]").forEach((choice) => choice.classList.toggle("selected", choice === button));
    $("submitResultsBtn").disabled = selectedMatchResult === null || selectedTaskCompleted === null;
  };
});
$("submitVoteBtn").onclick = async () => {
  if (!currentRoundId || !selectedVoteTarget || busy) return;
  $("submitVoteBtn").disabled = true;
  $("submitVoteBtn").textContent = "Vote submitted";
  $("submitVoteBtn").classList.add("submitted");
  try {
    const { error } = await db.rpc("submit_vote", {
      p_round_id: currentRoundId,
      p_target_player_id: selectedVoteTarget
    });
    if (error) throw error;
    $("submitVoteBtn").textContent = "Vote submitted";
    $("submitVoteBtn").classList.add("submitted");
    $("submitVoteBtn").disabled = true;
    await refreshLobby();
  } catch (error) {
    console.error(error);
    $("submitVoteBtn").textContent = "Submit vote";
    $("submitVoteBtn").classList.remove("submitted");
    $("submitVoteBtn").disabled = false;
    toast(error.message || "Couldn't submit your vote");
  }
};

$("newRoundBtn").onclick = () => {
  currentRoundId = null;
  assignmentLoadedFor = null;
  selectedVoteTarget = null;
  show("lobbyScreen");
  refreshLobby();
};

async function showFinalStandings() {
  stopLobbyRefresh();
  const { data, error } = await db.rpc("get_game_results", { p_room_code: currentRoomCode });
  if (error) { console.error(error); toast("Could not load final scores: " + error.message); return; }
  const { data: roomData, error: roomError } = await db.rpc("get_room_state", { p_room_code: currentRoomCode });
  if (roomError) { console.error(roomError); toast("Could not identify your final result: " + roomError.message); return; }
  const board = data.leaderboard || [];
  const myPlayerId = roomData.my_player_id;
  const topScore = board.length ? Number(board[0].score) : null;
  const tiedForFirst = board.filter(player => Number(player.score) === topScore);
  $("finalStandings").innerHTML = board.map((player, index) => {
    const isTied = tiedForFirst.length > 1 && Number(player.score) === topScore;
    const isMe = player.player_id === myPlayerId;
    const rowClass = (isMe ? "is-you " : "") + (isTied ? "game-tied" : isMe ? "game-self" : "");
    const tag = isTied ? ' <span class="neutral-tag">TIED</span>' : '';
    const rankClass = index === 0 ? "first" : index === 1 ? "second" : index === 2 ? "third" : "other";
    return '<div class="scoreboard-row ' + rowClass + '"><div class="rank-number rank-' + rankClass + '">' + (index + 1) +
      '</div><div class="scoreboard-player"><strong>' + escapeHtml(player.display_name) +
      tag + '</strong></div><div class="score-total"><strong class="leaderboard-score">' + player.score + '<small>PTS</small></strong></div></div>';
  }).join("");
  $("gameWinnerTitle").textContent = tiedForFirst.length === 1
    ? board[0].display_name + " wins!"
    : tiedForFirst.length > 1 ? "It's a tie!" : "Game complete";
  show("endScreen");
}
$("confirmEndGameBtn").onclick = async () => {
  $("confirmEndGameBtn").disabled = true;
  try {
    const { error } = await db.rpc("end_game", { p_room_code: currentRoomCode });
    if (error) throw error;
    $("endGameDialog").close();
    await showFinalStandings();
  } catch (error) { toast(error.message || "Could not end the game"); }
  finally { $("confirmEndGameBtn").disabled = false; }
};
$("cancelEndGameBtn").onclick = () => $("endGameDialog").close();
$("endGameBtn").onclick = () => $("endGameDialog").showModal();
$("backHomeBtn").onclick = () => {
  stopLobbyRefresh();
  currentRoomCode = null;
  currentRoundId = null;
  show("homeScreen");
};

$("submitResultsBtn").onclick = async () => {
  if (!currentRoundId || selectedMatchResult === null || selectedTaskCompleted === null || busy) return;
  let reportSubmitted = false;
  setBusy(true, "submitResultsBtn");
  try {
    const { data, error } = await db.rpc("submit_round_report", {
      p_round_id: currentRoundId,
      p_match_result: selectedMatchResult,
      p_task_completed: selectedTaskCompleted
    });
    if (error) throw error;
    reportSubmitted = true;
    $("submitResultsBtn").textContent = "Results submitted";
    $("submitResultsBtn").disabled = true;
    if (data.voting_open) {
      toast("All reports are in. Voting is opening.");
    } else {
      toast("Your results are saved. Waiting for the other players (" +
        data.reports_received + "/" + data.players_total + ").");
    }
    await refreshLobby();
  } catch (error) {
    console.error(error);
    toast(error.message || "Couldn't submit your results");
  } finally {
    setBusy(false, "submitResultsBtn");
    if (reportSubmitted) {
      $("submitResultsBtn").textContent = "Submitted";
      $("submitResultsBtn").classList.add("submitted");
      $("submitResultsBtn").disabled = true;
    }
  }
};

window.addEventListener("beforeunload", stopLobbyRefresh);
