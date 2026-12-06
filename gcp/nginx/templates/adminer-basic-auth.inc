# 方案 B：受 Nginx HTTP Basic Auth 密碼保護的 Adminer 路由
# 僅透過 ./scripts/03-setup-adminer-auth.sh 啟用；預設為關閉狀態。
location ^~ /db-admin/ {
    auth_basic "Restricted Database Admin";
    auth_basic_user_file /etc/nginx/auth/.htpasswd;

    resolver 127.0.0.11 valid=10s ipv6=off;
    set $adminer_upstream adminer:8080;
    rewrite ^/db-admin/(.*)$ /$1 break;
    proxy_pass http://$adminer_upstream;

    proxy_set_header Host              $host;
    proxy_set_header X-Real-IP         $remote_addr;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_read_timeout 120s;
}
