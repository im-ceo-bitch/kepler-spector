# SPECTOR Comfort · Пропорции седанов

Этот файл относится только к авторскому Comfort. Для трёх импортированных автомобилей см. [FLEET.md](FLEET.md).

Исходные боковые виды тарифа Comfort взяты из приложения. Модель, иллюстрация SVG и рельеф сгенерированы собственными скриптами из этого обновления. Из перечисленных ниже источников в приложение не переносились сторонние сетки, фотографии, логотипы или текстуры.

## Измерения

Колёсная база делится на полную длину кузова. У Comfort по центрам колёс между x=344 и x=1176 и при длине примерно 1308 пикселей эта величина составляет 63,6%. Это быстрый способ отсеять неподходящие пропорции. Дополнительно нужно сверять передний и задний свес, наклон стоек, контур крыши и положение колёс.

| Седан и источник | Длина, мм | База, мм | База / длина |
| --- | ---: | ---: | ---: |
| [Игровой Comfort](SPECTOR-Comfort-03.svg) | 4 655 | 2 962 | 63,6% |
| [BMW 5 Series Sedan G30, стр. 13](https://www.press.bmwgroup.com/asia/article/attachment/T0265143EN/370463#page=13) | 4 936 | 2 975 | 60,3% |
| [Mercedes-Benz E-Class W213, размеры в руководстве](https://static.oneweb.mercedes-benz.com/css-oom-assets/en-bh/pdf/mercedes-e-class-saloon-2016-september-w213-comand-owners-manual-1.pdf#page=437) | 4 923 | 2 939 | 59,7% |
| [Volkswagen Arteon R](https://www.volkswagen-newsroom.com/en/arteon-r-and-arteon-r-shooting-brake-test-drive-7003/technical-data-7015) | 4 866 | 2 838 | 58,3% |
| [Škoda Superb, лифтбек, 2024](https://cdn.skoda-storyboard.com/2024/03/TD-Superb-en_87b42ad4.pdf) | 4 912 | 2 841 | 57,8% |

Если привести BMW к длине Comfort, расстояние между осями станет примерно на 155 мм меньше, чем у игровой модели. Точная разница зависит от выбранного масштаба. Покупная модель с другой базой потребует переноса арок, дверей и опор подвески. Измерения из таблицы относятся к указанным модификациям. Версии моделей в каталогах могут отличаться.

## Проекции и эскизы

* На странице 13 в спецификации BMW выше представлены четыре вида с размерами. Также доступен [официальный лист размеров Škoda Superb 2019 года](https://www.skoda-storyboard.com/en/superb_dimensions/). Это материалы для визуальной сверки. Права на публикацию этих листов в игре не проверялись.
* [Белая BMW 5 Series F10 в профиль](https://commons.wikimedia.org/wiki/File:White_BMW_5_Series_F10_side_view.jpg) — фотография Renée Kools на Wikimedia Commons, лицензия [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Это другое поколение BMW.
* [Скала Джабаль-аль-Филь](https://www.experiencealula.com/en/places-to-go/elephant-rock) — ориентир для художественной арки. Её положение возле посёлка и форма заданы в canyon.py.

## Возможные 3D-референсы

В карточках Sketchfab указано CC Attribution. Файлы не скачивались и их происхождение, версии лицензий, топология, масштаб и пригодность для игры не проверены.

* [BMW 5 Series G30](https://sketchfab.com/3d-models/bmw-5-series-g30-mk7-2017-2024-280225d4a2074738b54e6b8cdca9c923) — Merc_TV
* [Mercedes-Benz E-Klasse](https://sketchfab.com/3d-models/mercedes-benz-e-klasse-2016-2023-739d0a68cadb4723a3bda83e7b661adc) — Merc_TV
* [Volkswagen Arteon](https://sketchfab.com/3d-models/volkswagen-arteon-be4640e14cd24a39860216944c133048) — MattDoesBlender
* [Škoda Superb 2017](https://sketchfab.com/3d-models/2017-skoda-superb-2da5059c3068448b9541eafb930a45a0) — BHP3D

Перед переносом сторонней сетки в коммерческое приложение проверьте права автора на геометрию и текстуры, точный текст лицензии на момент скачивания, ограничения по дизайну и марке. Копии из других игр с неподтверждёнными правами исключаются. Для [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/legalcode) сохраняются атрибуция, ссылка на источник и лицензию, информация об изменениях и необходимые уведомления. Права на товарные знаки лицензией не предоставляются.
