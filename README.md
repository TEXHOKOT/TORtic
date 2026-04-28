# TORtic
1. TARGET_IP="192.168.1.2" - your own ip server
2. chmod +x setup_tor.sh
3. Как использовать:
# Вариант 1: Интерактивный запрос (по умолчанию 10)
sudo ./setup_tor.sh

# Вариант 2: Сразу указать количество (например, 15)
sudo ./setup_tor.sh 15

# Вариант 3: Запустить с минимальным количеством (1-3)
sudo ./setup_tor.sh 3

На выходе SOCKS5 прокси:

ip server:9010+N
