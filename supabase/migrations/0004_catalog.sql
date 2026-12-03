-- Каталог: фото, эмодзи-обложки и много заведений. Запускать после 0003. Можно повторно.
alter table public.partners
  add column if not exists image_url text,
  add column if not exists emoji text,
  add column if not exists description text;
alter table public.partner_items
  add column if not exists image_url text,   -- ссылка на фото, например 'img/pizza.jpg' или URL из Supabase Storage
  add column if not exists emoji text,
  add column if not exists description text;

update public.partners
   set emoji = case name when 'Нова Пицца' then '🍕' when 'Аптека 24' then '💊' when 'Поликлиника №5' then '🏥' end
 where emoji is null and name in ('Нова Пицца','Аптека 24','Поликлиника №5');

with seed(pname, ptype, pemoji, addr, title, price, iemoji) as (values
  ('Нова Пицца','restaurant','🍕','пр. Кабанбай батыра 10','Маргарита',3500,'🍕'),
  ('Нова Пицца','restaurant','🍕','пр. Кабанбай батыра 10','Пепперони',4200,'🍕'),
  ('Нова Пицца','restaurant','🍕','пр. Кабанбай батыра 10','Кола 0.5 л',700,'🥤'),
  ('Нова Пицца','restaurant','🍕','пр. Кабанбай батыра 10','Тирамису',1800,'🍰'),
  ('Бешбармак Хаус','restaurant','🍲','ул. Сыганак 20','Бешбармак',3200,'🍲'),
  ('Бешбармак Хаус','restaurant','🍲','ул. Сыганак 20','Плов',2400,'🍛'),
  ('Бешбармак Хаус','restaurant','🍲','ул. Сыганак 20','Баурсаки',700,'🍩'),
  ('Бешбармак Хаус','restaurant','🍲','ул. Сыганак 20','Айран',500,'🥛'),
  ('Суши Мори','restaurant','🍣','ул. Достык 5','Ролл Филадельфия',3900,'🍣'),
  ('Суши Мори','restaurant','🍣','ул. Достык 5','Ролл Калифорния',3400,'🍱'),
  ('Суши Мори','restaurant','🍣','ул. Достык 5','Мисо-суп',1500,'🍜'),
  ('Бургер Лаб','restaurant','🍔','пр. Мангилик Ел 15','Чизбургер',2200,'🍔'),
  ('Бургер Лаб','restaurant','🍔','пр. Мангилик Ел 15','Картофель фри',1100,'🍟'),
  ('Бургер Лаб','restaurant','🍔','пр. Мангилик Ел 15','Милкшейк',1600,'🥤'),
  ('Кофе Нова','restaurant','☕','ул. Туран 3','Латте',1400,'☕'),
  ('Кофе Нова','restaurant','☕','ул. Туран 3','Капучино',1300,'☕'),
  ('Кофе Нова','restaurant','☕','ул. Туран 3','Круассан',900,'🥐'),
  ('Аптека 24','pharmacy','💊','пр. Туран 5','Парацетамол',600,'💊'),
  ('Аптека 24','pharmacy','💊','пр. Туран 5','Витамин C',1800,'🍊'),
  ('Аптека 24','pharmacy','💊','пр. Туран 5','Пластырь',400,'🩹'),
  ('Аптека 24','pharmacy','💊','пр. Туран 5','Термометр',3500,'🌡️'),
  ('Аптека Здоровье','pharmacy','💊','ул. Абая 30','Ибупрофен',900,'💊'),
  ('Аптека Здоровье','pharmacy','💊','ул. Абая 30','Сироп от кашля',2100,'🧴'),
  ('Аптека Здоровье','pharmacy','💊','ул. Абая 30','Медицинская маска',300,'😷'),
  ('Поликлиника №5','clinic','🏥','ул. Сарайшык 12','Результаты анализов',0,'📄'),
  ('Поликлиника №5','clinic','🏥','ул. Сарайшык 12','Рецепт и медкарта',0,'📋'),
  ('Городская больница №1','clinic','🏥','ул. Бейбитшилик 8','Выписка и документы',0,'📄'),
  ('Городская больница №1','clinic','🏥','ул. Бейбитшилик 8','Лекарства по назначению',0,'💉'),
  ('Нова Маркет','shop','🛒','ул. Орынбор 7','Молоко 1 л',650,'🥛'),
  ('Нова Маркет','shop','🛒','ул. Орынбор 7','Хлеб',250,'🍞'),
  ('Нова Маркет','shop','🛒','ул. Орынбор 7','Яйца, 10 шт',1100,'🥚'),
  ('Нова Маркет','shop','🛒','ул. Орынбор 7','Бананы, 1 кг',1400,'🍌'),
  ('Электро Нова','shop','🔌','ул. Кенесары 40','Наушники',12000,'🎧'),
  ('Электро Нова','shop','🔌','ул. Кенесары 40','Зарядка USB-C',5000,'🔌'),
  ('Электро Нова','shop','🔌','ул. Кенесары 40','Powerbank 10000',9000,'🔋')
),
new_partners as (
  insert into public.partners (name, type, city, address, emoji)
  select distinct on (s.pname) s.pname, s.ptype, 'Астана', s.addr, s.pemoji
    from seed s
   where not exists (select 1 from public.partners p where p.name = s.pname)
  returning id, name
)
insert into public.partner_items (partner_id, title, price, emoji)
select p.id, s.title, s.price, s.iemoji
  from seed s
  join (select id, name from public.partners
        union all
        select id, name from new_partners) p on p.name = s.pname
 where not exists (select 1 from public.partner_items i
                    where i.partner_id = p.id and i.title = s.title);
