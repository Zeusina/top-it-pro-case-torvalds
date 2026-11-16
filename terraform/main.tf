module "mgmt" {
    source = "./modules/network"

    name = "mgmt"
    cidr = "10.32.0.0/24"
}

module "dmz" {
    source = "./modules/network"


    name = "dmz"
    cidr = "10.32.1.0/24"   
}