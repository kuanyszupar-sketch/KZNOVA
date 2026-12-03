# NovaRescue — подземная доставка

Сайт (GitHub Pages) + Supabase. Без сервера и без npm.

## Структура
- `docs/index.html` — весь сайт (карта, геолокация, заказ, отслеживание)
- `docs/config.js` — адрес Supabase и публичный anon-ключ
- `supabase/migrations/` — SQL, запускать по порядку в Supabase → SQL Editor:
  `0001_init.sql` → `0002_novarescue.sql` → `0003_postamat_coords.sql` → `0004_catalog.sql`

## Запуск
1. Supabase: выполнить три SQL-файла по порядку.
2. Supabase → Authentication → Providers → включить **Anonymous sign-ins**.
3. В `docs/config.js` вписать Project URL и anon-ключ (НЕ service_role).
4. GitHub → Settings → Pages → Branch: основная ветка, папка `/docs`.

## Роботы и хаб
Функции `truck_depart`, `hub_receive`, `hub_dispatch`, `robot_claim_task`,
`robot_finish_task`, `confirm_pickup` вызываются только с сервера через service_role.
Этот ключ никогда не кладите в репозиторий или в браузерный код.

## Фото товаров
Положите картинки в папку `docs/img/` и пропишите путь в базе (Supabase → SQL Editor):

    update public.partner_items set image_url = 'img/pizza.jpg' where title = 'Маргарита';
    update public.partners      set image_url = 'img/nova-pizza.jpg' where name = 'Нова Пицца';

Пока фото нет, сайт показывает эмодзи-обложку.
