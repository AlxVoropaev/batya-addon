const $ = (id) => document.getElementById(id);
const form = $("setup");

async function command(message) {
  const reply = await chrome.runtime.sendMessage(message);
  if (reply?.error) throw new Error(reply.error);
  return reply?.result;
}

function render(status) {
  const connected = Boolean(status.uid);
  $("connected").hidden = !connected;
  form.hidden = connected && !status.canReconnect;
  $("connection").hidden = connected;
  for (const input of $("connection").querySelectorAll("input")) input.disabled = connected;
  if (connected) {
    const { device, paired, syncError, uid } = status;
    $("device").textContent = device?.name ?? `UID устройства: ${uid}`;
    if (device?.removalApprovedAt >= device?.removalRequestedAt && device?.removalApprovedAt) {
      $("state").textContent = "Родитель одобрил удаление. Администратор устройства может снять политику Chrome.";
    } else if (device?.removalRequestedAt) {
      $("state").textContent = "Запрос на удаление отправлен родителю.";
    } else if (!paired) {
      $("state").textContent = "Добавьте этот UID в приложении родителя и нажмите «Обновить».";
    } else {
      $("state").textContent = syncError?.startsWith("Chrome не принял") ? syncError :
        syncError ? "Настройки временно не обновились." : "Устройство подключено.";
    }
    $("remove").hidden = !device || Boolean(device.removalRequestedAt);
  }
  $("debug").hidden = !status.debug;
  $("details").replaceChildren();
  if (status.debug) {
    const { rules, lastSync, queued, dropped, uploadError, version } = status.debug;
    const details = {
      "Версия": version,
      "Активных правил": rules,
      "Последняя синхронизация": lastSync ? new Date(lastSync).toLocaleString("ru") : "—",
      "В очереди": queued,
      "Вытеснено из очереди": dropped,
      "Ошибка синхронизации": status.syncError ?? "—",
      "Ошибка отправки": uploadError ?? "—"
    };
    for (const [label, value] of Object.entries(details)) {
      const term = document.createElement("dt");
      const description = document.createElement("dd");
      term.textContent = label;
      description.textContent = value;
      $("details").append(term, description);
    }
  }
}

async function run(message) {
  const buttons = document.querySelectorAll("button");
  buttons.forEach((button) => { button.disabled = true; });
  $("error").hidden = true;
  try {
    render(await command(message));
  } catch (error) {
    $("error").textContent = error.message;
    $("error").hidden = false;
  } finally {
    buttons.forEach((button) => { button.disabled = false; });
  }
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  const fields = Object.fromEntries(new FormData(form));
  form.elements.password.value = "";
  void run({ type: "connect", ...fields });
});
$("sync").addEventListener("click", () => { void run({ type: "sync" }); });
$("remove").addEventListener("click", () => { void run({ type: "requestRemoval" }); });
void run({ type: "status" });
