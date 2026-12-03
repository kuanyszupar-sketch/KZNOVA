-- Координаты постаматов для карты. Запускать после 0002_novarescue.sql. Можно запускать повторно.
alter table public.postamats
  add column if not exists lat double precision,
  add column if not exists lng double precision;

update public.postamats set lat = 51.1283, lng = 71.4304
 where name like 'Постамат 1%' and lat is null;

insert into public.residential_complexes (name, city)
select v.name, 'Астана'
  from (values ('ЖК Сарыарка'), ('ЖК Нура'), ('ЖК Жайлау')) as v(name)
 where not exists (select 1 from public.residential_complexes c where c.name = v.name);

insert into public.postamats (complex_id, name, lat, lng)
select c.id, v.pname, v.lat, v.lng
  from (values
    ('ЖК Сарыарка', 'Постамат, двор',        51.1801, 71.4460),
    ('ЖК Нура',     'Постамат, главный вход', 51.1605, 71.4704),
    ('ЖК Жайлау',   'Постамат, подъезд Б',    51.0900, 71.4150)
  ) as v(cname, pname, lat, lng)
  join public.residential_complexes c on c.name = v.cname
 where not exists (select 1 from public.postamats p
                    where p.complex_id = c.id and p.name = v.pname);
