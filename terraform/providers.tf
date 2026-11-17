provider "openstack" { # Провайдер для управления vm, дисками, сетями
  cloud = "selectel"
}

locals { # Определяем путь к файлу clouds.yml, поиск происходит сначала в директории terraform, текущего проекта, затем в домашней директории пользователя
  clouds_path = [
    "./clouds.yml",
    pathexpand("~/.config/openstack/clouds.yml")
  ]

  clouds_file = try(
    [
      for p in local.clouds_path : p # Цикл, выбирающий все файлы из списка которые существует
      if fileexists(p)
    ][0], # Берем первый файл или вернем null(конфига нет)
    null
  )

  cloud = yamldecode(file(local.clouds_file)).clouds.selectel
}

provider "selectel" { # Второй провайдер - нужен для получения внешнего ip
  domain_name = local.cloud.auth.user_domain_name
  username    = local.cloud.auth.username
  password    = local.cloud.auth.password
  auth_url    = local.cloud.auth.auth_url
  auth_region = local.cloud.region_name
}
