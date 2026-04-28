#!/bin/bash
set -euo pipefail

# ================= НАСТРОЙКИ =================
TARGET_IP="138.124.16.143"
PORT_START=9010
TORRC_DIR="/etc/tor"
DATA_DIR="/var/lib/tor"
SERVICE_TEMPLATE="/etc/systemd/system/tor-multi@.service"
# ==============================================

# 1. Получаем количество экземпляров
INSTANCE_COUNT="${1:-}"
if [[ -z "$INSTANCE_COUNT" ]]; then
    read -rp "Введите количество экземпляров Tor (по умолчанию 10): " INSTANCE_COUNT
    INSTANCE_COUNT="${INSTANCE_COUNT:-10}"
fi

# 2. Валидация ввода
if ! [[ "$INSTANCE_COUNT" =~ ^[0-9]+$ ]] || [[ "$INSTANCE_COUNT" -lt 1 ]] || [[ "$INSTANCE_COUNT" -gt 50 ]]; then
    echo "❌ Ошибка: укажите целое число от 1 до 50."
    echo "   Использование: $0 <количество>"
    exit 1
fi

PORT_END=$((PORT_START + INSTANCE_COUNT - 1))

echo "🚀 Настройка ${INSTANCE_COUNT} независимых экземпляров Tor SOCKS5..."
echo "   IP: ${TARGET_IP}"
echo "   Порты: ${PORT_START}-${PORT_END}"
echo "   Ротация цепочек: 5 мин (MaxCircuitDirtiness 300)"
echo ""

# 3. Проверка прав root
if [[ $EUID -ne 0 ]]; then
    echo "❌ Ошибка: скрипт необходимо запускать от root (sudo -i)"
    exit 1
fi

# 4. Проверка наличия IP на интерфейсе
if ! ip -o addr show | grep -q "${TARGET_IP}"; then
    echo "⚠️  IP ${TARGET_IP} не найден в системе."
    echo "   Убедитесь, что он назначен сетевому интерфейсу, или измените TARGET_IP в скрипте."
    read -rp "Продолжить установку? (y/N) " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || exit 1
fi

# 5. Установка Tor и отключение стандартного сервиса
echo "📦 Установка Tor..."
apt update -qq
apt install -y tor

echo "🛑 Отключение стандартного tor.service..."
systemctl disable --now tor.service 2>/dev/null || true

# 6. Очистка старых конфигов (если скрипт запускается повторно)
echo "🧹 Очистка предыдущих конфигураций..."
for i in $(seq 1 50); do
    rm -f "${TORRC_DIR}/torrc.${i}"
done
rm -rf "${DATA_DIR}"{1..50}

# 7. Создание директорий и конфигов
echo "📁 Создание DataDirectory и torrc файлов..."
for i in $(seq 1 $INSTANCE_COUNT); do
    port=$((PORT_START + i - 1))
    dir="${DATA_DIR}${i}"
    conf="${TORRC_DIR}/torrc.${i}"

    mkdir -p "$dir"
    chown -R debian-tor:debian-tor "$dir"
    chmod 700 "$dir"

    cat > "$conf" <<EOF
SocksPort ${TARGET_IP}:${port}
DataDirectory ${dir}
MaxCircuitDirtiness 300
EOF
done

# 8. Создание systemd-шаблона
echo "⚙️  Создание systemd шаблона..."
cat > "$SERVICE_TEMPLATE" <<'EOF'
[Unit]
Description=Tor SOCKS5 Proxy Instance %i
After=network.target

[Service]
Type=simple
User=debian-tor
Group=debian-tor
ExecStart=/usr/bin/tor -f /etc/tor/torrc.%i
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

# 9. Включение и запуск всех экземпляров
echo "🔄 Активация и запуск сервисов..."
systemctl daemon-reload

# Отключаем все возможные старые юниты, чтобы избежать конфликтов
systemctl disable tor-multi@{11..50}.service 2>/dev/null || true

for i in $(seq 1 $INSTANCE_COUNT); do
    systemctl enable --now "tor-multi@${i}.service"
done

# 10. Ожидание инициализации
echo "⏳ Ожидание построения первых цепочек (30 сек)..."
sleep 30

# 11. Проверка статуса
echo ""
echo "✅ Проверка статуса:"
FAILED=0
for i in $(seq 1 $INSTANCE_COUNT); do
    port=$((PORT_START + i - 1))
    status=$(systemctl is-active "tor-multi@${i}.service" 2>/dev/null || echo "inactive")
    if [[ "$status" == "active" ]]; then
        echo "  🟢 Instance $i (Port $port): Running"
    else
        echo "  🔴 Instance $i (Port $port): $status"
        FAILED=1
    fi
done

# 12. Быстрый тест подключения
echo ""
echo "🧪 Тест SOCKS5 (порт ${PORT_START}):"
if curl -s --socks5 "${TARGET_IP}:${PORT_START}" --connect-timeout 10 \
     https://check.torproject.org/api/ip 2>/dev/null | grep -q '"ip"'; then
    IP_OUT=$(curl -s --socks5 "${TARGET_IP}:${PORT_START}" --connect-timeout 10 https://check.torproject.org/api/ip | grep -o '"ip":"[^"]*"' | cut -d'"' -f4)
    echo "  🌐 Подключение успешно! Внешний IP: ${IP_OUT}"
else
    echo "  ⚠️  Тест не прошёл. Проверьте логи: journalctl -u tor-multi@1.service -e"
fi

# 13. Итоговые рекомендации
echo ""
echo "📋 Готово! Сводка:"
echo "  • Конфиги: ${TORRC_DIR}/torrc.{1..${INSTANCE_COUNT}}"
echo "  • Данные:  ${DATA_DIR}{1..${INSTANCE_COUNT}}"
echo "  • Логи:    journalctl -u tor-multi@{1..${INSTANCE_COUNT}}.service -f"
echo ""
if [[ $FAILED -eq 0 ]]; then
    echo "🎉 Все ${INSTANCE_COUNT} экземпляров работают стабильно."
else
    echo "⚠️  Часть экземпляров не запустилась. Проверьте логи и права на директории."
fi

# Опционально: правило UFW
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "active"; then
    echo ""
    echo "🔒 UFW активен. Добавьте правило для доступа к прокси:"
    echo "  sudo ufw allow from 192.168.0.0/16 to ${TARGET_IP} port ${PORT_START}:${PORT_END} proto tcp"
fi

# Совет по ресурсам
MEM_EST=$((INSTANCE_COUNT * 25))
echo ""
echo "💡 Примерное потребление RAM: ~${MEM_EST} МБ (по ~25 МБ на экземпляр)."
echo "   При >20 экземплярах рекомендуется увеличить LimitNOFILE в systemd-шаблоне до 100000."
