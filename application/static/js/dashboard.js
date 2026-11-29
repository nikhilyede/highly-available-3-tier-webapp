
(function () {
  "use strict";

  const $ = (id) => document.getElementById(id);
  const root = document.documentElement;

  let selectedInstance = null;
  let history = [];
  let lastData = null;
  let requestSequence = 0;

  function stamp() {
    return new Date().toLocaleTimeString();
  }

  function log(message, level = "") {
    const container = $("log");
    const entry = document.createElement("div");
    entry.className = "l " + level;

    const time = document.createElement("span");
    time.textContent = stamp();

    entry.append(time, document.createTextNode(" " + message));
    container.prepend(entry);

    while (container.children.length > 40) {
      container.lastChild.remove();
    }
  }

  function setText(id, value) {
    const element = $(id);
    if (element) element.textContent = value;
  }

  function renderFleet(instances, regionName) {
    const fleet = $("fleet");
    fleet.replaceChildren();

    if (!instances.length) {
      const empty = document.createElement("div");
      empty.className = "empty";
      empty.textContent =
        "No EC2 instances found in " + regionName + ".";
      fleet.append(empty);
      return;
    }

    instances.forEach((instance) => {
      const card = document.createElement("article");
      card.className = "ic" +
        (selectedInstance === instance.id ? " sel" : "");

      card.addEventListener("click", () => {
        selectedInstance =
          selectedInstance === instance.id ? null : instance.id;
        history = [];
        renderFleet(instances);
        updateChart();
      });

      const top = document.createElement("div");
      top.className = "top";

      const dot = document.createElement("span");
      dot.className = "dot s-" + instance.state;

      const name = document.createElement("b");
      name.textContent = instance.name;

      const region = document.createElement("span");
      region.className = "rg";
      region.textContent = instance.region;

      top.append(dot, name, region);

      const type = document.createElement("div");
      type.className = "ty";
      type.textContent = instance.type + " · " + instance.state;

      const cpu = document.createElement("div");
      cpu.className = "cpu";

      const cpuValue = document.createElement("span");
      cpuValue.className = "cv";
      cpuValue.textContent =
        instance.cpu === null ? "N/A" : instance.cpu + "%";

      const track = document.createElement("div");
      track.className = "track";

      const bar = document.createElement("i");
      bar.className = "bar";
      bar.style.width =
        instance.cpu === null ? "0%" : instance.cpu + "%";

      if (instance.cpu > 80) bar.classList.add("hot");
      else if (instance.cpu > 60) bar.classList.add("warm");

      track.append(bar);
      cpu.append(cpuValue, track);

      const details = document.createElement("small");
      details.textContent =
        "Private IP: " + (instance.private_ip || "Not assigned");

      card.append(top, type, cpu, details);
      fleet.append(card);
    });
  }


  function renderTargetHealth(loadBalancers, regionName) {
    const totals = {
      healthy: 0,
      unhealthy: 0,
      initial: 0,
      draining: 0
    };

    loadBalancers.forEach((lb) => {
      Object.keys(totals).forEach((state) => {
        totals[state] += lb.target_health?.[state] || 0;
      });
    });

    const ids = {
      healthy: "thHealthy",
      unhealthy: "thUnhealthy",
      initial: "thInitial",
      draining: "thDraining"
    };

    Object.entries(ids).forEach(([state, id]) => {
      setText(id, totals[state]);
    });

    const message = $("thMessage");

    if (!loadBalancers.length) {
      message.textContent =
        "No AWS load balancers found in " + regionName + ".";
    } else {
      message.textContent =
        loadBalancers.length + " load balancer(s) monitored across " +
        loadBalancers.reduce(
          (count, lb) => count + (lb.target_groups?.length || 0), 0
        ) + " target group(s).";
    }
  }


  function renderAlerts(alarms, summary = {}) {
    const container = $("alerts");
    container.replaceChildren();

    const activeCount = summary.ALARM ??
      alarms.filter(alarm => alarm.state === "ALARM").length;

    setText("kAl", activeCount);

    const overview = document.createElement("div");
    overview.className = "alarm-summary";

    [
      ["ALARM", "Critical"],
      ["OK", "Healthy"],
      ["INSUFFICIENT_DATA", "Awaiting data"]
    ].forEach(([state, label]) => {
      const count = document.createElement("div");
      count.className = "alarm-count alarm-" +
        state.toLowerCase().replaceAll("_", "-");

      const value = document.createElement("strong");
      value.textContent = summary[state] ?? 0;

      const caption = document.createElement("span");
      caption.textContent = label;

      count.append(value, caption);
      overview.append(count);
    });

    container.append(overview);

    if (!alarms.length) {
      const empty = document.createElement("div");
      empty.className = "empty";
      empty.textContent = "No CloudWatch alarms found in this region.";
      container.append(empty);
      return;
    }

    const stateInfo = {
      ALARM: {
        label: "Threshold breached",
        explanation: "The monitored metric has crossed its configured alarm threshold."
      },
      OK: {
        label: "Operating normally",
        explanation: "The latest evaluated metric is within the configured threshold."
      },
      INSUFFICIENT_DATA: {
        label: "Waiting for metric data",
        explanation: "CloudWatch does not currently have enough datapoints to evaluate this alarm."
      }
    };

    alarms.forEach(alarm => {
      const stateValue = alarm.state || "UNKNOWN";
      const stateClass = stateValue.toLowerCase().replaceAll("_", "-");
      const info = stateInfo[stateValue] || {
        label: "Status unavailable",
        explanation: "CloudWatch returned an unrecognized alarm state."
      };

      const item = document.createElement("div");
      item.className = "al state-" + stateClass;

      const message = document.createElement("p");
      const name = document.createElement("b");
      name.textContent = alarm.name || "Unnamed alarm";

      const state = document.createElement("span");
      state.className = "alarm-state";
      state.textContent = info.label;

      message.append(name, state);

      const explanation = document.createElement("small");
      explanation.className = "alarm-explanation";
      explanation.textContent = info.explanation;

      if (alarm.reason) {
        explanation.title = alarm.reason;
      }

      const details = document.createElement("div");
      details.className = "alarm-detail";

      const metricParts = [];
      if (alarm.namespace && alarm.metric_name) {
        metricParts.push(alarm.namespace + " / " + alarm.metric_name);
      }
      if (alarm.period) {
        metricParts.push("Period: " + alarm.period + "s");
      }
      if (alarm.threshold !== undefined && alarm.threshold !== null) {
        const thresholdUnit =
          alarm.namespace === "AWS/EC2" && alarm.metric_name === "CPUUtilization"
            ? "%"
            : "";
        metricParts.push("Threshold: " + alarm.threshold + thresholdUnit);
      }

      if (Array.isArray(alarm.dimensions) && alarm.dimensions.length) {
        const dimensions = alarm.dimensions
          .map(d => d.Name + ": " + d.Value)
          .join(" · ");
        metricParts.push(dimensions);
      }

      details.textContent = metricParts.length
        ? metricParts.join("  |  ")
        : (alarm.type || "CloudWatch") + " alarm · " + (alarm.region || "");

      const metadata = document.createElement("small");
      metadata.className = "alarm-meta";

      let updatedText = "Last state update unavailable";
      if (alarm.updated_at) {
        const date = new Date(alarm.updated_at);
        if (!Number.isNaN(date.getTime())) {
          updatedText = "Last state update: " +
            date.toLocaleString([], {
              dateStyle: "medium",
              timeStyle: "short"
            });
        }
      }

      metadata.textContent = updatedText;

      const actions = document.createElement("small");
      actions.className = "alarm-actions";
      actions.textContent = alarm.actions_enabled
        ? "Alarm actions enabled"
        : "Alarm actions disabled";

      item.append(message, explanation, details, metadata, actions);
      container.append(item);
    });
  }

  function addInfoRow(container, label, value, status = "") {
    const row = document.createElement("div");
    row.className = "info-row";

    const name = document.createElement("span");
    name.className = "info-label";
    name.textContent = label;

    const detail = document.createElement("strong");
    detail.className = "info-value" + (status ? " " + status : "");
    detail.textContent =
      value === null || value === undefined || value === ""
        ? "Not available"
        : String(value);

    row.append(name, detail);
    container.append(row);
  }

  function renderInfrastructure(infra) {
    const container = $("infrastructure");
    container.replaceChildren();

    if (!infra) {
      container.textContent = "Infrastructure data is unavailable.";
      return;
    }

    setText("kSubnet", infra.subnet_count ?? "—");
    setText(
      "kVpc",
      infra.vpc ? (infra.vpc.state || "Available") : "Not deployed"
    );

    if (infra.vpc) {
      const networkDetails = [infra.vpc.state, infra.vpc.cidr]
        .filter(Boolean).join(" · ");
      addInfoRow(container, "VPC network", networkDetails || "Available", "good");
      if (infra.vpc.id) addInfoRow(container, "VPC ID", infra.vpc.id);
    } else {
      addInfoRow(container, "VPC", "Not deployed in this region", "warn");
    }

    addInfoRow(container, "Subnets", infra.subnet_count ?? 0);
    addInfoRow(
      container,
      "Availability zones",
      [...new Set((infra.subnets || []).map(s => s.az).filter(Boolean))].join(", ") || "—"
    );

    const subnetDetails = (infra.subnets || []).map(s => {
      const parts = [s.az, s.public === true ? "Public" :
        s.public === false ? "Private" : null,
        s.available_ips !== undefined ? s.available_ips + " IPs available" : null,
        s.cidr].filter(Boolean);
      return parts.join(" · ");
    }).filter(Boolean);

    if (subnetDetails.length) {
      addInfoRow(container, "Subnet layout", subnetDetails.join(" | "));
    }

    if (infra.internet_gateway) {
      addInfoRow(
        container,
        "Internet Gateway",
        [infra.internet_gateway.state, infra.internet_gateway.id]
          .filter(Boolean).join(" · "),
        "good"
      );
    } else {
      addInfoRow(container, "Internet Gateway", "Not found", "warn");
    }

    const nat = infra.nat_gateways || [];
    const natAvailable = nat.filter(n => n.state === "available").length;
    addInfoRow(
      container,
      "NAT Gateways",
      natAvailable + " available / " + nat.length + " total",
      nat.length && natAvailable === nat.length ? "good" : "warn"
    );

    if (infra.autoscaling) {
      const asg = infra.autoscaling;
      addInfoRow(container, "Auto Scaling Group", asg.name || "Available");
      addInfoRow(
        container,
        "Capacity",
        (asg.in_service ?? "—") + " in service · desired " + (asg.desired ?? "—")
      );
      addInfoRow(
        container,
        "Min / Desired / Max",
        [asg.min, asg.desired, asg.max].map(v => v ?? "—").join(" / ")
      );
    } else {
      addInfoRow(container, "Auto Scaling Group", "Not deployed in this region", "warn");
    }

    if (infra.s3) {
      addInfoRow(container, "Artifact storage", infra.s3.bucket || infra.s3.region || "Available");
      if (infra.s3.region) addInfoRow(container, "Storage region", infra.s3.region);
      addInfoRow(container, "S3 objects", (infra.s3.object_count ?? 0) + " object(s)");

      const artifact = (infra.s3.objects || []).find(
        object => object.key === "application.zip"
      );
      if (artifact) {
        addInfoRow(
          container,
          "Application package",
          artifact.key + " · " + (artifact.size_bytes / 1024).toFixed(1) + " KB",
          "good"
        );
      }
    } else {
      addInfoRow(container, "Artifact storage", "Not deployed in this region", "warn");
    }

    (infra.errors || []).forEach(error => {
      addInfoRow(container, error.service + " API", error.message, "bad");
    });
  }
  function renderServices(infra, snsTopics = []) {
    const container = $("services");
    container.replaceChildren();

    if (!infra) {
      container.textContent = "Service data is unavailable.";
      return;
    }

    const db = infra.rds;
    if (db) {
      if (db.id) addInfoRow(container, "Database identifier", db.id);
      addInfoRow(
        container,
        "Database engine",
        [db.engine, db.version].filter(Boolean).join(" ") || "—"
      );
      addInfoRow(
        container,
        "RDS status",
        db.status || "Unknown",
        db.status === "available" ? "good" : "warn"
      );
      if (db.class) addInfoRow(container, "Instance class", db.class);
      if (db.endpoint) addInfoRow(container, "Endpoint", db.endpoint);
      if (db.port) addInfoRow(container, "Port", db.port);

      if (db.multi_az !== undefined) {
        addInfoRow(
          container,
          "Multi-AZ",
          db.multi_az ? "Enabled" : "Disabled",
          db.multi_az ? "good" : "warn"
        );
      }
      if (db.storage_encrypted !== undefined) {
        addInfoRow(
          container,
          "Storage encryption",
          db.storage_encrypted ? "Enabled" : "Disabled",
          db.storage_encrypted ? "good" : "warn"
        );
      }
    } else {
      addInfoRow(container, "RDS database", "Not deployed in this region", "warn");
    }

    const asg = infra.autoscaling;
    if (asg) {
      addInfoRow(
        container,
        "Auto Scaling health",
        (asg.in_service ?? "—") + " / " + (asg.desired ?? "—") + " in service",
        asg.in_service >= asg.desired ? "good" : "warn"
      );
      if (asg.health) addInfoRow(container, "Health check type", asg.health);
    }

    const parameter = infra.ssm_parameter;
    if (parameter) {
      if (parameter.name) addInfoRow(container, "SSM parameter", parameter.name);
      if (parameter.type) addInfoRow(container, "Parameter type", parameter.type);
      addInfoRow(
        container,
        "Parameter availability",
        parameter.available ? "Available" : "Unavailable",
        parameter.available ? "good" : "bad"
      );
    }

    const topics = Array.isArray(snsTopics) ? snsTopics : [];
    addInfoRow(container, "SNS topics", topics.length);

    if (topics.length) {
      topics.forEach(topic => {
        const details = [
          topic.region,
          (topic.subscription_count ?? 0) + " subscription(s)"
        ].filter(Boolean).join(" · ");
        addInfoRow(container, topic.name || "SNS topic", details);
      });
    } else {
      addInfoRow(container, "SNS notifications", "No topics found in this region");
    }
  }
  function buildCpuSeries() {
    if (!lastData) return [];
    const instances = lastData.ec2.filter(instance => instance.state === "running");
    if (selectedInstance) {
      const selected = instances.find(instance => instance.id === selectedInstance);
      return (selected?.cpu_history || []).map(point => ({
        timestamp: new Date(point.timestamp),
        value: Number(point.value)
      })).filter(point => Number.isFinite(point.value));
    }

    const buckets = new Map();
    instances.forEach(instance => {
      (instance.cpu_history || []).forEach(point => {
        const key = new Date(point.timestamp).toISOString();
        if (!buckets.has(key)) buckets.set(key, []);
        buckets.get(key).push(Number(point.value));
      });
    });

    return [...buckets.entries()].map(([timestamp, values]) => ({
      timestamp: new Date(timestamp),
      value: values.reduce((sum, value) => sum + value, 0) / values.length
    })).sort((a, b) => a.timestamp - b.timestamp);
  }

  function updateChart() {
    if (!lastData) return;

    const series = buildCpuSeries();
    const line = $("ln");
    const area = $("area");
    const dots = $("chartDots");
    const grid = $("chartGrid");
    const labels = $("chartLabels");
    const valueLabel = $("chV");
    const title = $("chT");

    title.textContent = selectedInstance
      ? "CPU: " + (lastData.ec2.find(item => item.id === selectedInstance)?.name || "selected instance")
      : "CPU utilization · fleet average";

    [line, area, dots, grid, labels].forEach(node => node.replaceChildren());

    if (!series.length) {
      valueLabel.textContent = "No CloudWatch datapoints";
      $("chartRange").textContent = "Waiting for historical CPU metrics";
      line.setAttribute("d", "");
      area.setAttribute("d", "");
      const note = document.createElementNS("http://www.w3.org/2000/svg", "text");
      note.setAttribute("x", "360"); note.setAttribute("y", "122");
      note.setAttribute("text-anchor", "middle"); note.setAttribute("class", "chart-empty-label");
      note.textContent = "CloudWatch has not returned CPU datapoints yet";
      labels.append(note);
      return;
    }

    const latest = series[series.length - 1].value;
    const minValue = Math.min(...series.map(point => point.value));
    const maxValue = Math.max(...series.map(point => point.value));
    const spread = maxValue - minValue;
    const padding = Math.max(2.5, spread * 0.5);
    let yMin = Math.max(0, minValue - padding);
    let yMax = Math.min(100, maxValue + padding);
    if (yMax - yMin < 3) {
      const midpoint = (minValue + maxValue) / 2;
      yMin = Math.max(0, midpoint - 2.5);
      yMax = Math.min(100, midpoint + 2.5);
    }
    if (yMax <= yMin) { yMin = 0; yMax = 5; }

    const left = 48, right = 704, top = 18, bottom = 204;
    const width = right - left, height = bottom - top;
    const xFor = index => series.length === 1 ? left + width / 2 : left + (index * width / (series.length - 1));
    const yFor = value => bottom - ((value - yMin) / (yMax - yMin)) * height;

    for (let tick = 0; tick <= 4; tick++) {
      const value = yMin + ((yMax - yMin) * tick / 4);
      const y = bottom - (height * tick / 4);
      const lineEl = document.createElementNS("http://www.w3.org/2000/svg", "line");
      lineEl.setAttribute("x1", left); lineEl.setAttribute("x2", right);
      lineEl.setAttribute("y1", y); lineEl.setAttribute("y2", y);
      lineEl.setAttribute("class", "chart-grid-line");
      grid.append(lineEl);
      const label = document.createElementNS("http://www.w3.org/2000/svg", "text");
      label.setAttribute("x", "36"); label.setAttribute("y", y + 4);
      label.setAttribute("text-anchor", "end"); label.setAttribute("class", "chart-axis-label");
      label.textContent = value.toFixed(value < 10 ? 1 : 0) + "%";
      labels.append(label);
    }

    const coords = series.map((point, index) => [xFor(index), yFor(point.value)]);
    let path = `M${coords[0][0].toFixed(1)} ${coords[0][1].toFixed(1)}`;
    for (let index = 0; index < coords.length - 1; index++) {
      const p0 = coords[Math.max(0, index - 1)];
      const p1 = coords[index];
      const p2 = coords[index + 1];
      const p3 = coords[Math.min(coords.length - 1, index + 2)];
      const c1x = p1[0] + (p2[0] - p0[0]) / 6;
      const c1y = p1[1] + (p2[1] - p0[1]) / 6;
      const c2x = p2[0] - (p3[0] - p1[0]) / 6;
      const c2y = p2[1] - (p3[1] - p1[1]) / 6;
      path += ` C${c1x.toFixed(1)} ${c1y.toFixed(1)},${c2x.toFixed(1)} ${c2y.toFixed(1)},${p2[0].toFixed(1)} ${p2[1].toFixed(1)}`;
    }
    line.setAttribute("d", path);
    area.setAttribute("d", `${path} L${coords[coords.length - 1][0].toFixed(1)} ${bottom} L${coords[0][0].toFixed(1)} ${bottom} Z`);

    coords.forEach(([x, y], index) => {
      const circle = document.createElementNS("http://www.w3.org/2000/svg", "circle");
      circle.setAttribute("cx", x); circle.setAttribute("cy", y);
      circle.setAttribute("r", index === coords.length - 1 ? "5.5" : "3.2");
      circle.setAttribute("class", index === coords.length - 1 ? "chart-dot latest" : "chart-dot");
      dots.append(circle);
    });

    const first = series[0].timestamp;
    const last = series[series.length - 1].timestamp;
    const firstLabel = document.createElementNS("http://www.w3.org/2000/svg", "text");
    firstLabel.setAttribute("x", left); firstLabel.setAttribute("y", "236"); firstLabel.setAttribute("class", "chart-axis-label");
    firstLabel.textContent = first.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
    const lastLabel = document.createElementNS("http://www.w3.org/2000/svg", "text");
    lastLabel.setAttribute("x", right); lastLabel.setAttribute("y", "236"); lastLabel.setAttribute("text-anchor", "end"); lastLabel.setAttribute("class", "chart-axis-label");
    lastLabel.textContent = last.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
    labels.append(firstLabel, lastLabel);

    valueLabel.textContent = latest.toFixed(2) + "%";
    $("chartRange").textContent = `${series.length} CloudWatch datapoints · range ${yMin.toFixed(0)}–${yMax.toFixed(0)}%`;
  }

  function updateRegionSelector(regions, currentRegion) {
    const selector = $("region");
    if (!selector) return;

    const previous = selector.value;
    const available = [...new Set([
      ...regions,
      currentRegion
    ].filter(Boolean))].sort();

    selector.replaceChildren();

    const allOption = document.createElement("option");
    allOption.value = "all";
    allOption.textContent = "All regions";
    selector.append(allOption);

    available.forEach((region) => {
      const option = document.createElement("option");
      option.value = region;
      option.textContent = region;
      selector.append(option);
    });

    selector.value = previous === "all" || available.includes(previous)
      ? previous
      : currentRegion;
  }

  function render(data) {
    lastData = data;

    updateRegionSelector(
      data.available_regions || [],
      data.region
    );

    const summary = data.summary;
    const running = summary.running_instances;
    const total = summary.total_instances;

    setText("kRun", running);
    setText("kOf", "of " + total + " total instances");

    setText(
      "kCpu",
      summary.average_cpu === null
        ? "N/A"
        : summary.average_cpu + "%"
    );


    setText("fleetCount", data.ec2.length + " INSTANCES");
    renderFleet(data.ec2, data.region);
    renderTargetHealth(data.load_balancers, data.region);
    renderAlerts(
      data.all_alarms || data.alarms || [],
      data.alarm_summary || {}
    );
    setText(
      "infraRegion",
      "· " + (
        data.region === "all"
          ? "Project region: " + data.infrastructure.region
          : "Region: " + data.infrastructure.region
      )
    );

    renderInfrastructure(data.infrastructure);
    renderServices(data.infrastructure, data.sns_topics || []);
    updateChart();

    log(
      "AWS data refreshed from " + data.region,
      "ok"
    );

    if (data.errors.length) {
      data.errors.forEach((error) => {
        log(
          error.service + " access error: " + error.message,
          "bad"
        );
      });
    }
  }

  async function refresh(forceRefresh = false) {
    const requestId = ++requestSequence;
    const selectedRegion = $("region").value;

    try {
      const response = await fetch(
        "/api/aws/overview?region=" + encodeURIComponent(selectedRegion) +
          (forceRefresh ? "&refresh=1" : ""),
        { cache: "no-store" }
      );

      let data;
      try {
        data = await response.json();
      } catch {
        throw new Error("The AWS API returned an invalid response");
      }

      if (requestId !== requestSequence) return;

      if (!response.ok) {
        throw new Error(
          data.error || "AWS API returned HTTP " + response.status
        );
      }

      if (data.region !== selectedRegion) {
        throw new Error("AWS API returned data for a different region");
      }

      render(data);
    } catch (error) {
      if (requestId !== requestSequence) return;
      log("AWS monitoring unavailable: " + error.message, "bad");
    }
  }

  $("region").addEventListener("change", () => {
    const region = $("region").value;

    selectedInstance = null;
    history = [];
    lastData = null;
    requestSequence++;

    $("fleet").textContent = "Loading EC2 instances for " + region + "…";
    $("infrastructure").textContent =
      "Loading infrastructure for " + region + "…";
    $("services").textContent =
      "Loading services for " + region + "…";

    setText("kRun", "—");
    setText("kOf", "Loading " + region);
    setText("kCpu", "—");
    setText("kSubnet", "—");
    setText("kVpc", "Loading " + region);
    setText("kAl", "—");
    setText("infraRegion", "· Loading " + region);
    setText("thHealthy", "0");
    setText("thUnhealthy", "0");
    setText("thInitial", "0");
    setText("thDraining", "0");
    setText("thMessage", "Loading load balancers for " + region + "…");

    $("ln").setAttribute("d", "");
    $("area").setAttribute("d", "");

    log("Switching AWS region to " + region);
    refresh();
  });

  function setTheme(theme) {
    root.dataset.theme = theme;
    try { localStorage.setItem("cloudops-theme", theme); } catch (_) {}
    $("theme").textContent = theme === "dark" ? "☀" : "◐";
  }

  let themeInitialized = false;
  try {
    const savedTheme = localStorage.getItem("cloudops-theme");
    if (savedTheme === "dark" || savedTheme === "light") {
      setTheme(savedTheme);
      themeInitialized = true;
    }
  } catch (_) {}
  if (!themeInitialized) setTheme("dark");

  $("theme").addEventListener("click", () => {
    setTheme(root.dataset.theme === "dark" ? "light" : "dark");
  });
  $("refreshDashboard").addEventListener("click", () => {
    const button = $("refreshDashboard");
    button.disabled = true;
    button.classList.add("is-loading");
    refresh(true).finally(() => {
      button.disabled = false;
      button.classList.remove("is-loading");
    });
  });

  log("Connecting to AWS monitoring API...");
  refresh();
  refreshApplicationHealth();

  window.setInterval(refresh, 90000);
  window.setInterval(refreshApplicationHealth, 60000);

  const clock = $("clock");
  if (clock) {
    window.setInterval(() => {
      clock.textContent = stamp() + " local";
    }, 1000);
  }

})();
